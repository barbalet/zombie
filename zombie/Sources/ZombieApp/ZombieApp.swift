import SwiftUI

#if canImport(AppKit)
import AppKit
#endif

#if canImport(UIKit)
import UIKit
#endif

#if SWIFT_PACKAGE
import ZombieCore
#endif

@main
struct ZombieApp: App {
    @StateObject private var store = ZombieAppStore()

    var body: some Scene {
        WindowGroup("zombie") {
            ZombieRootView()
                .environmentObject(store)
        }
        .commands {
            CommandMenu("Scenario") {
                Button("Run Regression Preview") {
                    store.runSelectedScenario()
                }
                .keyboardShortcut("r", modifiers: [.command])

                Button("Show Playable Games") {
                    store.showPlayableGames()
                }
                .keyboardShortcut("0", modifiers: [.command])

                Button("Show All Scenarios") {
                    store.showAllScenarios()
                }
                .keyboardShortcut("9", modifiers: [.command])

                Button("Show Early Scenarios") {
                    store.showTier(.early)
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button("Show Vehicle Scenarios") {
                    store.showTier(.vehicle)
                }
                .keyboardShortcut("2", modifiers: [.command])

                Button("Show Aircraft Scenarios") {
                    store.showTier(.aircraft)
                }
                .keyboardShortcut("3", modifiers: [.command])

                Button("Show Mortar Scenarios") {
                    store.showTier(.mortar)
                }
                .keyboardShortcut("4", modifiers: [.command])
            }

            CommandMenu("Play") {
                Button("Next Actor") {
                    store.selectNextHumanActor()
                }
                .keyboardShortcut("n", modifiers: [])

                Button("Cancel Selection") {
                    store.cancelPlaySelection()
                }
                .keyboardShortcut(.escape, modifiers: [])

                Button("Wait") {
                    store.waitSelectedActorInActiveGame()
                }
                .keyboardShortcut("w", modifiers: [])

                Button("End Turn") {
                    store.endTurnInActiveGame()
                }
                .keyboardShortcut("e", modifiers: [])
            }
        }
    }
}

enum PlayActionMode: String, CaseIterable, Identifiable {
    case move
    case attack

    var id: String { rawValue }
}

enum PlayLogFilter: String, CaseIterable, Identifiable {
    case all
    case movement
    case attacks
    case ai
    case outcome

    var id: String { rawValue }

    var title: String {
        rawValue.capitalized
    }

    func includes(_ event: ScenarioEvent) -> Bool {
        switch self {
        case .all:
            return true
        case .movement:
            return event.phase.contains("move")
        case .attacks:
            return event.phase.contains("attack")
        case .ai:
            return event.phase.hasPrefix("ai-")
        case .outcome:
            return event.phase == "outcome"
        }
    }
}

final class ZombieAppStore: ObservableObject {
    @Published var catalog = ZombieScenarioCatalog(schemaVersion: 1, scenarios: [])
    @Published var selectedScenarioID: String?
    @Published var selectedTier: ScenarioTier?
    @Published var selectedCollectionID = ScenarioLibrary.playableCollectionID
    @Published var searchText = ""
    @Published var result: RegressionResult?
    @Published var activeGame: PlayableGameState?
    @Published var activeAbstractGame: AbstractPlayableGameState?
    @Published var savedGame: PlayableGameState?
    @Published var selectedHumanSide: ForceSide = .player
    @Published var selectedAIDifficulty: PlayableAIDifficulty = .standard
    @Published var selectedPlayAction: PlayActionMode = .move
    @Published var selectedPlayLogFilter: PlayLogFilter = .all
    @Published var playError: String?
    @Published var validationIssues: [ScenarioValidationIssue] = []
    @Published var status = "Loading scenarios..."
    @Published var completionRecords: [ScenarioCompletionRecord] = []
    @Published var playableCompletionRecords: [PlayableCompletionRecord] = []
    @Published var earlyReplayResults: [PlayableReplayResult] = []

    private let simulator = ZombieSkirmishSimulator()
    private let activeGameSaveKey = "zombie.activeGameSave.v1"
    private let activeGameBackupSaveKey = "zombie.activeGameSave.backup.v1"
    private let playableCompletionRecordsKey = "zombie.playableCompletionRecords.v1"

    init() {
        do {
            catalog = try ScenarioCatalog.bundled()
            validationIssues = ScenarioCatalog.validate(catalog)
            savedGame = loadSavedGame()
            playableCompletionRecords = loadPlayableCompletionRecords()
            earlyReplayResults = PlayableGameEngine.runEarlyCorpusReplay(catalog)
            selectedScenarioID = filteredScenarios.first?.id
            if let savedGame {
                selectedScenarioID = savedGame.scenarioID
                selectedHumanSide = savedGame.humanSide
                selectedAIDifficulty = savedGame.difficulty
                status = "\(catalog.scenarios.count) scenarios loaded. Saved Play Mode run available."
            } else {
                status = "\(catalog.scenarios.count) scenarios loaded. Engine \(FieldOfChaosAdapter.engineVersion)."
            }
        } catch {
            status = String(describing: error)
        }
    }

    var filteredScenarios: [ZombieScenario] {
        let searched = ScenarioLibrary.search(searchText, in: catalog)
        let selectedCollection = ScenarioLibrary.collections(for: catalog).first { $0.id == selectedCollectionID }
        let scenarios = searched.filter { scenario in
            if let selectedCollection, selectedCollection.id != "all", !selectedCollection.scenarioIDs.contains(scenario.id) {
                return false
            }
            guard let selectedTier else {
                return true
            }
            return scenario.tier == selectedTier
        }
        return scenarios.sorted { left, right in
            if left.date == right.date {
                return left.title < right.title
            }
            return left.date < right.date
        }
    }

    var playableSetSummary: String {
        let playable = ScenarioLibrary.playableScenarios(in: catalog)
        let tactical = playable.filter { $0.tier == .early }.count
        let abstract = playable.count - tactical
        return "\(playable.count) playable games ready: \(tactical) tactical, \(abstract) abstract."
    }

    var selectedScenario: ZombieScenario? {
        if let selectedScenarioID,
           let scenario = catalog.scenarios.first(where: { $0.id == selectedScenarioID }) {
            return scenario
        }
        return filteredScenarios.first
    }

    func showPlayableGames() {
        selectedCollectionID = ScenarioLibrary.playableCollectionID
        selectedTier = nil
        refreshSelectedScenario()
    }

    func showAllScenarios() {
        selectedCollectionID = "all"
        selectedTier = nil
        refreshSelectedScenario()
    }

    func selectCollection(_ collectionID: String) {
        selectedCollectionID = collectionID
        selectedTier = nil
        refreshSelectedScenario()
    }

    func showTier(_ tier: ScenarioTier?) {
        selectedCollectionID = "all"
        selectedTier = tier
        refreshSelectedScenario()
    }

    func runSelectedScenario() {
        guard let selectedScenario else {
            status = "No scenario selected."
            return
        }
        result = simulator.run(selectedScenario)
        upsertCompletion(for: selectedScenario, result: result)
        status = "\(selectedScenario.title): \(result?.outcome ?? "no outcome")."
    }

    func startSelectedGame() {
        guard let selectedScenario else {
            status = "No scenario selected."
            return
        }
        let availability = ScenarioPlayAvailability.forScenario(selectedScenario)
        guard availability.allowsPlayMode else {
            playError = "\(selectedScenario.title) is \(availability.title.lowercased()) content and cannot be started in Play Mode."
            status = "\(selectedScenario.title): \(playError ?? "Play Mode unavailable")."
            return
        }
        do {
            if selectedScenario.tier == .early {
                activeGame = try PlayableGameEngine.start(selectedScenario, humanSide: selectedHumanSide, difficulty: selectedAIDifficulty)
                activeAbstractGame = nil
                persistActiveGame()
            } else {
                activeAbstractGame = try PlayableAbstractEngine.start(selectedScenario, humanSide: selectedHumanSide, difficulty: selectedAIDifficulty)
                activeGame = nil
                clearSavedGame()
            }
            result = nil
            selectedPlayAction = .move
            playError = nil
            status = "\(selectedScenario.title): Play Mode started."
        } catch {
            playError = String(describing: error)
            status = "\(selectedScenario.title): \(playError ?? "Play Mode unavailable")."
        }
    }

    func selectActor(_ actorID: String?) {
        activeGame?.selectedActorID = actorID
        activeGame?.moveTarget = nil
        activeGame?.attackTargetID = nil
        playError = nil
    }

    func cancelPlaySelection() {
        activeGame?.selectedActorID = nil
        activeGame?.moveTarget = nil
        activeGame?.attackTargetID = nil
        playError = nil
    }

    func selectNextHumanActor() {
        guard let activeGame else {
            playError = "Start or resume Play Mode before selecting an actor."
            return
        }
        let actors = activeGame.actors
            .filter { $0.side == activeGame.humanSide && $0.active && !$0.acted }
            .sorted { $0.id < $1.id }
        guard !actors.isEmpty else {
            playError = "No active human actors remain this turn."
            return
        }
        let currentIndex = actors.firstIndex { $0.id == activeGame.selectedActorID } ?? -1
        let next = actors[(currentIndex + 1) % actors.count]
        selectActor(next.id)
    }

    func selectPlayAction(_ action: PlayActionMode, in scenario: ZombieScenario) {
        selectedPlayAction = action
        guard let activeGame, activeGame.phase == .humanActivation else {
            playError = "Play Mode is not waiting for a human action."
            return
        }
        guard let actorID = activeGame.selectedActorID else {
            playError = "Select an actor before choosing an action."
            return
        }
        switch action {
        case .move:
            playError = legalMoves(for: scenario).isEmpty ? "No legal moves for \(actorName(actorID, in: scenario))." : nil
        case .attack:
            playError = legalTargets(for: scenario).isEmpty ? "No legal targets for \(actorName(actorID, in: scenario))." : nil
        }
    }

    func runEarlyReplayCorpus() {
        earlyReplayResults = PlayableGameEngine.runEarlyCorpusReplay(catalog, difficulty: selectedAIDifficulty)
        let failures = earlyReplayResults.filter { !$0.passed }
        status = failures.isEmpty ? "Early replay corpus passed from both sides." : "Early replay corpus has \(failures.count) issue(s)."
    }

    func legalMoves(for scenario: ZombieScenario) -> [GridPoint] {
        guard let activeGame, activeGame.scenarioID == scenario.id, let actorID = activeGame.selectedActorID else {
            return []
        }
        return PlayableGameEngine.legalMoveDestinations(for: actorID, in: activeGame, scenario: scenario)
    }

    func legalTargets(for scenario: ZombieScenario) -> [PlayableActorState] {
        guard let activeGame, activeGame.scenarioID == scenario.id, let actorID = activeGame.selectedActorID else {
            return []
        }
        return PlayableGameEngine.legalAttackTargets(for: actorID, in: activeGame, scenario: scenario)
    }

    func moveSelectedActor(to destination: GridPoint, in scenario: ZombieScenario) {
        guard let actorID = activeGame?.selectedActorID else {
            return
        }
        apply(.move(actorID: actorID, destination: destination), in: scenario)
    }

    func attackSelectedTarget(_ targetID: String, in scenario: ZombieScenario) {
        guard let actorID = activeGame?.selectedActorID else {
            return
        }
        apply(.attack(actorID: actorID, targetID: targetID), in: scenario)
    }

    func waitSelectedActor(in scenario: ZombieScenario) {
        guard let actorID = activeGame?.selectedActorID else {
            playError = "Select an actor before waiting."
            return
        }
        apply(.wait(actorID: actorID), in: scenario)
    }

    func waitSelectedActorInActiveGame() {
        if let activeAbstractGame, let scenario = catalog.scenarios.first(where: { $0.id == activeAbstractGame.scenarioID }) {
            applyAbstract(.hold, in: scenario)
            return
        }
        guard let scenario = activeScenario else {
            playError = "Start or resume Play Mode before waiting."
            return
        }
        waitSelectedActor(in: scenario)
    }

    func endTurn(in scenario: ZombieScenario) {
        apply(.endTurn, in: scenario)
    }

    func endTurnInActiveGame() {
        if let activeAbstractGame, let scenario = catalog.scenarios.first(where: { $0.id == activeAbstractGame.scenarioID }) {
            applyAbstract(.resolve, in: scenario)
            return
        }
        guard let scenario = activeScenario else {
            playError = "Start or resume Play Mode before ending the turn."
            return
        }
        endTurn(in: scenario)
    }

    func completeTutorialRun(in scenario: ZombieScenario) {
        guard scenario.sensitivityTags.contains("fictional-training") else {
            playError = "Tutorial completion is only available for training scenarios."
            return
        }
        do {
            let finished = try PlayableGameEngine.runSmokePlaythrough(scenario, humanSide: selectedHumanSide, difficulty: selectedAIDifficulty)
            activeGame = finished
            playError = nil
            upsertPlayableCompletion(for: scenario, game: finished)
            clearSavedGame()
            status = "\(scenario.title): tutorial complete."
        } catch {
            playError = String(describing: error)
            status = "\(scenario.title): \(playError ?? "Tutorial blocked")."
        }
    }

    func resumeSavedGame() {
        guard let savedGame else {
            status = "No saved Play Mode run."
            return
        }
        activeGame = savedGame
        activeAbstractGame = nil
        selectedScenarioID = savedGame.scenarioID
        selectedHumanSide = savedGame.humanSide
        selectedAIDifficulty = savedGame.difficulty
        selectedPlayAction = .move
        playError = nil
        status = "\(activeScenario?.title ?? savedGame.scenarioID): Play Mode resumed."
    }

    func filteredEvents(for game: PlayableGameState) -> [ScenarioEvent] {
        game.events.filter { selectedPlayLogFilter.includes($0) }
    }

    func copySeed(_ seed: UInt32) {
        copyText(String(seed))
        status = "Replay seed copied: \(seed)."
    }

    func copyPlayLogExport(for scenario: ZombieScenario) {
        do {
            let export: String
            if let game = activeGame, game.scenarioID == scenario.id {
                export = try PlayableLogExporter.jsonLines(for: game, scenario: scenario)
            } else if let game = activeAbstractGame, game.scenarioID == scenario.id {
                export = try PlayableLogExporter.jsonLines(for: game, scenario: scenario)
            } else {
                playError = "Start Play Mode before exporting a log."
                return
            }
            copyText(export)
            status = "\(scenario.title): play log copied as JSONL."
        } catch {
            playError = "Could not export Play Mode log."
            status = "\(scenario.title): \(playError ?? "Export failed")."
        }
    }

    func copyPlaySummary(for scenario: ZombieScenario) {
        let summary: String
        if let game = activeGame, game.scenarioID == scenario.id {
            summary = PlayableLogExporter.summary(for: game, scenario: scenario)
        } else if let game = activeAbstractGame, game.scenarioID == scenario.id {
            summary = PlayableLogExporter.summary(for: game, scenario: scenario)
        } else {
            playError = "Start Play Mode before exporting a summary."
            return
        }
        copyText(summary)
        status = "\(scenario.title): play summary copied."
    }

    private func copyText(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    func abandonActiveGame() {
        if let activeGame {
            let scenarioTitle = catalog.scenarios.first { $0.id == activeGame.scenarioID }?.title ?? activeGame.scenarioID
            self.activeGame = nil
            selectedPlayAction = .move
            playError = nil
            clearSavedGame()
            status = "\(scenarioTitle): Play Mode abandoned."
            return
        }

        guard let activeAbstractGame else {
            status = "No active Play Mode run."
            return
        }
        let scenarioTitle = catalog.scenarios.first { $0.id == activeAbstractGame.scenarioID }?.title ?? activeAbstractGame.scenarioID
        self.activeAbstractGame = nil
        selectedPlayAction = .move
        playError = nil
        status = "\(scenarioTitle): Play Mode abandoned."
    }

    func applyAbstract(_ command: AbstractPlayableCommand, in scenario: ZombieScenario) {
        guard let activeAbstractGame else {
            return
        }
        do {
            let hadOutcome = activeAbstractGame.outcome != nil
            self.activeAbstractGame = try PlayableAbstractEngine.applying(command, to: activeAbstractGame, scenario: scenario)
            playError = nil
            if let outcome = self.activeAbstractGame?.outcome {
                if !hadOutcome, let game = self.activeAbstractGame {
                    upsertPlayableCompletion(for: scenario, abstractGame: game)
                }
                status = "\(scenario.title): \(outcome)."
            } else {
                status = "\(scenario.title): Abstract Play Mode turn \(self.activeAbstractGame?.turn ?? 1)."
            }
        } catch {
            playError = String(describing: error)
            status = "\(scenario.title): \(playError ?? "Command blocked")."
        }
    }

    private func apply(_ command: PlayableCommand, in scenario: ZombieScenario) {
        guard let activeGame else {
            return
        }
        do {
            let hadOutcome = activeGame.outcome != nil
            self.activeGame = try PlayableGameEngine.applying(command, to: activeGame, scenario: scenario)
            playError = nil
            if let outcome = self.activeGame?.outcome {
                if !hadOutcome, let game = self.activeGame {
                    upsertPlayableCompletion(for: scenario, game: game)
                }
                clearSavedGame()
                status = "\(scenario.title): \(outcome)."
            } else {
                persistActiveGame()
                status = "\(scenario.title): Play Mode turn \(self.activeGame?.turn ?? 1)."
            }
        } catch {
            playError = String(describing: error)
            status = "\(scenario.title): \(playError ?? "Command blocked")."
        }
    }

    var collections: [ScenarioCollection] {
        ScenarioLibrary.collections(for: catalog)
    }

    var selectedCompletion: ScenarioCompletionRecord? {
        guard let id = selectedScenario?.id else {
            return nil
        }
        return completionRecords.first { $0.scenarioID == id }
    }

    var selectedPlayableCompletion: PlayableCompletionRecord? {
        guard let id = selectedScenario?.id else {
            return nil
        }
        return playableCompletionRecords.first { $0.scenarioID == id && $0.humanSide == selectedHumanSide && $0.difficulty == selectedAIDifficulty }
    }

    var activeScenario: ZombieScenario? {
        guard let scenarioID = activeGame?.scenarioID else {
            return nil
        }
        return catalog.scenarios.first { $0.id == scenarioID }
    }

    private func upsertCompletion(for scenario: ZombieScenario, result: RegressionResult?) {
        guard let result else {
            return
        }
        let record = ScenarioCompletionRecord(
            scenarioID: scenario.id,
            lastOutcome: result.outcome,
            lastSeed: UInt32(result.events.count),
            completedRuns: (completionRecords.first { $0.scenarioID == scenario.id }?.completedRuns ?? 0) + 1,
            updatedAt: Date()
        )
        completionRecords.removeAll { $0.scenarioID == scenario.id }
        completionRecords.append(record)
    }

    private func upsertPlayableCompletion(for scenario: ZombieScenario, game: PlayableGameState) {
        guard let outcome = game.outcome else {
            return
        }
        let id = "\(scenario.id)-\(game.humanSide.rawValue)-\(game.difficulty.rawValue)"
        let completedRuns = (playableCompletionRecords.first { $0.id == id }?.completedRuns ?? 0) + 1
        let record = PlayableCompletionRecord(
            scenarioID: scenario.id,
            humanSide: game.humanSide,
            difficulty: game.difficulty,
            lastOutcome: outcome,
            lastSeed: game.seed,
            completedRuns: completedRuns,
            updatedAt: Date()
        )
        playableCompletionRecords.removeAll { $0.id == id }
        playableCompletionRecords.append(record)
        persistPlayableCompletionRecords()
    }

    private func upsertPlayableCompletion(for scenario: ZombieScenario, abstractGame: AbstractPlayableGameState) {
        guard let outcome = abstractGame.outcome else {
            return
        }
        let id = "\(scenario.id)-\(abstractGame.humanSide.rawValue)-\(abstractGame.difficulty.rawValue)"
        let completedRuns = (playableCompletionRecords.first { $0.id == id }?.completedRuns ?? 0) + 1
        let record = PlayableCompletionRecord(
            scenarioID: scenario.id,
            humanSide: abstractGame.humanSide,
            difficulty: abstractGame.difficulty,
            lastOutcome: outcome,
            lastSeed: abstractGame.seed,
            completedRuns: completedRuns,
            updatedAt: Date()
        )
        playableCompletionRecords.removeAll { $0.id == id }
        playableCompletionRecords.append(record)
        persistPlayableCompletionRecords()
    }

    private func actorName(_ actorID: String, in scenario: ZombieScenario) -> String {
        scenario.actors.first { $0.id == actorID }?.name ?? actorID
    }

    private func persistActiveGame() {
        guard let activeGame, activeGame.outcome == nil else {
            clearSavedGame()
            return
        }
        do {
            let save = PlayableGameSave(state: activeGame)
            let data = try PlayableSaveCodec.encode(save)
            if let previous = UserDefaults.standard.data(forKey: activeGameSaveKey) {
                UserDefaults.standard.set(previous, forKey: activeGameBackupSaveKey)
            }
            UserDefaults.standard.set(data, forKey: activeGameSaveKey)
            UserDefaults.standard.set(data, forKey: activeGameBackupSaveKey)
            savedGame = activeGame
        } catch {
            playError = "Could not save Play Mode run."
        }
    }

    private func clearSavedGame() {
        UserDefaults.standard.removeObject(forKey: activeGameSaveKey)
        UserDefaults.standard.removeObject(forKey: activeGameBackupSaveKey)
        savedGame = nil
    }

    private func loadSavedGame() -> PlayableGameState? {
        PlayableSaveCodec.recoveredState(
            primary: UserDefaults.standard.data(forKey: activeGameSaveKey),
            backup: UserDefaults.standard.data(forKey: activeGameBackupSaveKey)
        )
    }

    private func persistPlayableCompletionRecords() {
        guard let data = try? JSONEncoder().encode(playableCompletionRecords) else {
            return
        }
        UserDefaults.standard.set(data, forKey: playableCompletionRecordsKey)
    }

    private func loadPlayableCompletionRecords() -> [PlayableCompletionRecord] {
        guard let data = UserDefaults.standard.data(forKey: playableCompletionRecordsKey),
              let records = try? JSONDecoder().decode([PlayableCompletionRecord].self, from: data) else {
            return []
        }
        return records
    }

    func refreshSelectedScenario() {
        let scenarios = filteredScenarios
        if let selectedScenarioID, scenarios.contains(where: { $0.id == selectedScenarioID }) {
            return
        }
        selectedScenarioID = scenarios.first?.id
    }
}

struct ZombieRootView: View {
    @EnvironmentObject private var store: ZombieAppStore

    var body: some View {
        NavigationSplitView {
            List(selection: $store.selectedScenarioID) {
                Section("Search") {
                    TextField("Search", text: $store.searchText)
                    Picker("Collection", selection: Binding(
                        get: { store.selectedCollectionID },
                        set: { store.selectCollection($0) }
                    )) {
                        ForEach(store.collections) { collection in
                            Text(collection.title).tag(collection.id)
                        }
                    }
                }
                Section("Play") {
                    Button {
                        store.showPlayableGames()
                    } label: {
                        Label("Playable Games", systemImage: "gamecontroller")
                    }
                    Text(store.playableSetSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Filters") {
                    Button("All") { store.showAllScenarios() }
                    ForEach(ScenarioTier.allCases) { tier in
                        Button(tier.rawValue.capitalized) {
                            store.showTier(tier)
                        }
                    }
                }
                Section("Scenarios") {
                    ForEach(store.filteredScenarios) { scenario in
                        HStack {
                            Label(scenario.title, systemImage: symbol(for: scenario.tier))
                            Spacer()
                            AvailabilityBadgeView(availability: ScenarioPlayAvailability.forScenario(scenario))
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(scenario.title), \(ScenarioPlayAvailability.forScenario(scenario).title)")
                            .tag(Optional(scenario.id))
                    }
                }
            }
            .navigationTitle("zombie")
            .onChange(of: store.searchText) { _ in
                store.refreshSelectedScenario()
            }
        } detail: {
            ScenarioDetailView(scenario: store.selectedScenario)
                .frame(minWidth: 820, minHeight: 620)
        }
    }

    private func symbol(for tier: ScenarioTier) -> String {
        switch tier {
        case .early: return "scope"
        case .vehicle: return "car"
        case .checkpoint: return "building.columns"
        case .aircraft: return "airplane"
        case .mortar: return "scope"
        case .deferred: return "clock"
        case .excluded: return "xmark.octagon"
        }
    }
}

struct ScenarioDetailView: View {
    @EnvironmentObject private var store: ZombieAppStore
    let scenario: ZombieScenario?

    var body: some View {
        guard let scenario else {
            return AnyView(Text("No scenario selected.").padding())
        }

        return AnyView(
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(scenario.title)
                                .font(.largeTitle)
                                .fontWeight(.semibold)
                            Text("\(scenario.date) - \(scenario.place)")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 6) {
                            Text(scenario.tier.rawValue.uppercased())
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.thinMaterial)
                            AvailabilityBadgeView(availability: ScenarioPlayAvailability.forScenario(scenario))
                        }
                    }

                    Text(store.status)
                        .foregroundStyle(.secondary)

                    Text(scenario.scopeWarning)
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    HStack {
                        Link("Wikipedia", destination: scenario.source.wikipedia)
                        Button {
                            store.runSelectedScenario()
                        } label: {
                            Label("Run Preview", systemImage: "play.fill")
                        }
                        .disabled(!scenario.playable)
                    }

                    PlaySetupPanelView(scenario: scenario)

                    Text(objectiveText(for: scenario))
                        .font(.headline)

                    ConfidenceView(confidence: scenario.dataConfidence)

                    if let game = store.activeGame, game.scenarioID == scenario.id {
                        PlayModeView(scenario: scenario, game: game)
                    } else if let abstractGame = store.activeAbstractGame, abstractGame.scenarioID == scenario.id {
                        AbstractPlayModeView(scenario: scenario, game: abstractGame)
                    } else {
                        ScenarioBoardView(scenario: scenario)
                            .frame(maxWidth: 760)
                    }

                    HStack(alignment: .top, spacing: 24) {
                        ForceListView(title: "Forces", forces: scenario.forces)
                        ActorListView(title: "Actors", actors: scenario.actors)
                    }

                    if scenario.hasVisibleMechanics {
                        MechanicsView(mechanics: scenario.mechanics)
                    }

                    if let completion = store.selectedCompletion {
                        Text("Previewed \(completion.completedRuns)x, latest outcome: \(completion.lastOutcome)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let completion = store.selectedPlayableCompletion {
                        Text("Manual plays \(completion.completedRuns)x as \(sideName(completion.humanSide, in: scenario)) on \(completion.difficulty.title), latest outcome: \(completion.lastOutcome)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let result = store.result, result.scenarioID == scenario.id {
                        EventLogView(result: result)
                    }

                    Text(scenario.implementationNotes)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
            }
        )
    }

    private func sideName(_ side: ForceSide, in scenario: ZombieScenario) -> String {
        scenario.forces.first { $0.side == side }.map { "\($0.name) - \($0.unit)" } ?? side.rawValue.capitalized
    }

    private func objectiveText(for scenario: ZombieScenario) -> String {
        if scenario.tier == .early {
            return PlayableGameEngine.objectiveBriefing(for: scenario, humanSide: store.selectedHumanSide)
        }
        return PlayableAbstractEngine.sideBriefing(for: scenario, humanSide: store.selectedHumanSide)
    }
}

struct AvailabilityBadgeView: View {
    let availability: ScenarioPlayAvailability

    var body: some View {
        Label(availability.title, systemImage: symbol)
            .font(.caption)
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(background)
            .accessibilityLabel("Availability \(availability.title)")
    }

    private var symbol: String {
        switch availability {
        case .playable:
            return "checkmark.circle"
        case .preview:
            return "eye"
        case .deferred:
            return "clock"
        case .excluded:
            return "xmark.octagon"
        }
    }

    private var background: Color {
        switch availability {
        case .playable:
            return Color.green.opacity(0.16)
        case .preview:
            return Color.blue.opacity(0.14)
        case .deferred:
            return Color.orange.opacity(0.16)
        case .excluded:
            return Color.red.opacity(0.14)
        }
    }
}

struct PlaySetupPanelView: View {
    @EnvironmentObject private var store: ZombieAppStore
    let scenario: ZombieScenario

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Play Setup")
                    .font(.headline)
                Spacer()
                Button {
                    store.runEarlyReplayCorpus()
                } label: {
                    Label("Replay Early Corpus", systemImage: "arrow.triangle.2.circlepath")
                }

                Button {
                    store.startSelectedGame()
                } label: {
                    Label("Start Game", systemImage: "flag.checkered")
                }
                .disabled(!canStartGame)

                if store.savedGame?.scenarioID == scenario.id {
                    Button {
                        store.resumeSavedGame()
                    } label: {
                        Label("Resume Game", systemImage: "arrow.clockwise")
                    }
                }
            }

            HStack(alignment: .top, spacing: 18) {
                Picker("Play Side", selection: $store.selectedHumanSide) {
                    ForEach(ForceSide.allCases, id: \.self) { side in
                        Text(sideName(side)).tag(side)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 260)

                Picker("AI", selection: $store.selectedAIDifficulty) {
                    ForEach(PlayableAIDifficulty.allCases) { difficulty in
                        Text(difficulty.title).tag(difficulty)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)
            }

            HStack(alignment: .top, spacing: 16) {
                ForEach(ForceSide.allCases, id: \.self) { side in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(sideName(side))
                            .font(.subheadline)
                            .fontWeight(side == store.selectedHumanSide ? .semibold : .regular)
                        Text(PlayableGameEngine.forceSummary(for: side, in: scenario))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            HStack {
                Label(replaySummary, systemImage: availabilityIcon)
                    .font(.caption)
                Spacer()
                Text(policyText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(12)
        .background(Color.black.opacity(0.04))
    }

    private var replaySummary: String {
        if scenario.tier != .early {
            return PlayableAbstractEngine.availability(scenario)
        }
        let relevant = store.earlyReplayResults.filter { result in
            scenario.tier != .early || result.scenarioID == scenario.id
        }
        guard !relevant.isEmpty else {
            return "No early replay results yet."
        }
        let passed = relevant.filter(\.passed).count
        return "Replay \(passed)/\(relevant.count) side runs passed."
    }

    private var canStartGame: Bool {
        ScenarioPlayAvailability.forScenario(scenario).allowsPlayMode
    }

    private var policyText: String {
        guard ScenarioPlayAvailability.forScenario(scenario).allowsPlayMode else {
            return PlayableAbstractEngine.availability(scenario)
        }
        if scenario.tier == .early {
            return PlayableGameEngine.fogOfWarPolicy
        }
        switch scenario.tier {
        case .vehicle:
            return PlayableAbstractEngine.vehiclePlayPolicy
        case .checkpoint:
            return PlayableAbstractEngine.checkpointPlayPolicy
        case .aircraft:
            return PlayableAbstractEngine.advancedPlayPolicy
        default:
            return PlayableAbstractEngine.availability(scenario)
        }
    }

    private var availabilityIcon: String {
        if scenario.tier == .early {
            return store.earlyReplayResults.allSatisfy(\.passed) ? "checkmark.seal" : "exclamationmark.triangle"
        }
        return ScenarioPlayAvailability.forScenario(scenario).allowsPlayMode ? "checkmark.seal" : "eye"
    }

    private func sideName(_ side: ForceSide) -> String {
        scenario.forces.first { $0.side == side }.map { "\($0.name) - \($0.unit)" } ?? side.rawValue.capitalized
    }
}

/// Shared pointy-top geometry for terrain, hit testing, and movement highlights.
struct HexTileShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for index in 0..<6 {
            let angle = Double(index) * .pi / 3 - .pi / 2
            let point = CGPoint(x: rect.midX + cos(angle) * rect.width / sqrt(3),
                                y: rect.midY + sin(angle) * rect.height / 2)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

private enum HexTerrain: String, CaseIterable {
    case field = "Field", vegetation = "Vegetation", road = "Road", building = "Building"
    case wall = "Wall", water = "Water", rail = "Rail", border = "Border"
    case helipad = "Helipad", protected = "Protected"

    var color: Color {
        switch self {
        case .field: return Color(red: 0.70, green: 0.78, blue: 0.48)
        case .vegetation: return Color(red: 0.26, green: 0.49, blue: 0.29)
        case .road: return Color(red: 0.65, green: 0.65, blue: 0.60)
        case .building: return Color(red: 0.69, green: 0.43, blue: 0.27)
        case .wall: return Color(red: 0.32, green: 0.34, blue: 0.32)
        case .water: return Color(red: 0.30, green: 0.59, blue: 0.73)
        case .rail: return Color(red: 0.49, green: 0.44, blue: 0.38)
        case .border: return Color(red: 0.80, green: 0.67, blue: 0.37)
        case .helipad: return Color(red: 0.48, green: 0.63, blue: 0.63)
        case .protected: return Color(red: 0.39, green: 0.36, blue: 0.48)
        }
    }

    static func at(_ point: GridPoint, in map: ScenarioMap) -> HexTerrain {
        let tags = map.tags(at: point)
        if tags.contains(.protected) || map.protectedCells.contains(point) { return .protected }
        if tags.contains(.wall) { return .wall }
        if tags.contains(.river) { return .water }
        if tags.contains(.building) || tags.contains(.base) || tags.contains(.checkpoint) { return .building }
        if tags.contains(.helipad) { return .helipad }
        if tags.contains(.rail) { return .rail }
        if tags.contains(.road) || tags.contains(.lane) || tags.contains(.exit) { return .road }
        if tags.contains(.cover) || tags.contains(.hedge) || tags.contains(.elevation) { return .vegetation }
        if tags.contains(.border) { return .border }
        return .field
    }
}

struct HexMapView<Tile: View>: View {
    let map: ScenarioMap
    var blueLabel = "Blue force"
    var redLabel = "Red force"
    @ViewBuilder let tile: (GridPoint) -> Tile
    @State private var zoom: CGFloat = 1

    private var aspectRatio: CGFloat {
        sqrt(3) * (CGFloat(map.width) + 0.5) / (1.5 * CGFloat(map.height - 1) + 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(map.width) × \(map.height) hexes · \(map.cellYards) yd / hex")
                    .font(.caption).monospacedDigit()
                Spacer()
                Button { zoom = max(1, zoom - 0.5) } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .disabled(zoom == 1)
                .accessibilityLabel("Zoom out hex map")
                Button { zoom = min(3, zoom + 0.5) } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .disabled(zoom == 3)
                .accessibilityLabel("Zoom in hex map")
            }
            GeometryReader { geometry in
                let boardWidth = geometry.size.width * zoom
                let hexWidth = boardWidth / (CGFloat(map.width) + 0.5)
                let radius = hexWidth / sqrt(3)
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        ForEach(0..<(map.width * map.height), id: \.self) { index in
                            let point = GridPoint(x: index % map.width, y: index / map.width)
                            tile(point)
                                .frame(width: hexWidth, height: radius * 2)
                                .position(x: hexWidth * (CGFloat(point.x) + 0.5 + (point.y % 2 == 1 ? 0.5 : 0)),
                                          y: radius * (1 + 1.5 * CGFloat(point.y)))
                        }
                    }
                    .frame(width: boardWidth, height: boardWidth / aspectRatio)
                }
                .background(Color(red: 0.16, green: 0.20, blue: 0.17))
            }
            .aspectRatio(aspectRatio, contentMode: .fit)
            .accessibilityIdentifier("hex-map")

            let terrain = Set(map.cells.map { HexTerrain.at($0.point, in: map) })
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 85), alignment: .leading)], alignment: .leading, spacing: 4) {
                ForEach(HexTerrain.allCases.filter { terrain.contains($0) }, id: \.self) { type in
                    HStack(spacing: 4) {
                        HexTileShape().fill(type.color).frame(width: 12, height: 14)
                        Text(type.rawValue).font(.caption2)
                    }
                }
            }
            HStack(spacing: 12) {
                Label("Objective", systemImage: "diamond.fill").foregroundStyle(.purple)
                Label(blueLabel, systemImage: "circle.fill").foregroundStyle(.blue)
                Label(redLabel, systemImage: "circle.fill").foregroundStyle(.red)
            }
            .font(.caption2)
        }
        .padding(10)
        .background(Color.primary.opacity(0.04))
    }
}

struct HexTerrainTile: View {
    let map: ScenarioMap
    let point: GridPoint
    var objective = false

    var body: some View {
        HexTileShape()
            .fill(HexTerrain.at(point, in: map).color)
            .overlay { HexTileShape().stroke(Color.black.opacity(0.25), lineWidth: 0.6) }
            .overlay {
                if objective {
                    HexTileShape().stroke(Color.purple, lineWidth: 2.5)
                    Image(systemName: "diamond.fill")
                        .resizable().scaledToFit().padding(5).foregroundStyle(.purple)
                }
            }
    }
}

struct ScenarioBoardView: View {
    let scenario: ZombieScenario

    var body: some View {
        HexMapView(map: scenario.map) { point in
            HexTerrainTile(map: scenario.map, point: point, objective: scenario.objective.point == point)
                .overlay {
                    if let actor = scenario.actors.first(where: { $0.position == point }) {
                        Circle().fill(actor.side == .player ? Color.blue : Color.red)
                            .overlay(Circle().stroke(.white, lineWidth: 1)).padding(3)
                    } else if scenario.mechanics.vehicles.contains(where: { $0.path.contains(point) }) {
                        Circle().fill(Color.yellow).padding(6)
                    } else if scenario.mechanics.aircraft.contains(where: { $0.path.contains(point) }) {
                        Image(systemName: "airplane").font(.system(size: 9)).foregroundStyle(.blue)
                    } else if scenario.mechanics.indirectFire.contains(where: { $0.target == point || $0.scatter.contains(point) }) {
                        Image(systemName: "scope").font(.system(size: 10)).foregroundStyle(.red)
                    } else if scenario.mechanics.explosives.contains(where: { $0.point == point }) {
                        Image(systemName: "burst.fill").font(.system(size: 10)).foregroundStyle(.orange)
                    }
                }
                .accessibilityLabel("\(HexTerrain.at(point, in: scenario.map).rawValue) hex \(point.id)")
        }
    }
}

struct ConfidenceView: View {
    let confidence: DataConfidence

    var body: some View {
        HStack {
            Label("Roster \(confidence.roster)", systemImage: "person.2")
            Label("Map \(confidence.map)", systemImage: "map")
            Label("Weapons \(confidence.weapons)", systemImage: "scope")
            Label("Timing \(confidence.timing)", systemImage: "clock")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct ForceListView: View {
    let title: String
    let forces: [ScenarioForce]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ForEach(forces) { force in
                VStack(alignment: .leading) {
                    Text(force.name).fontWeight(.semibold)
                    Text(force.unit).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ActorListView: View {
    let title: String
    let actors: [ScenarioActor]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ForEach(actors) { actor in
                HStack {
                    Circle().fill(actor.side == .player ? Color.blue : Color.red).frame(width: 8, height: 8)
                    Text(actor.name)
                    Text(actor.weapon.rawValue).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct MechanicsView: View {
    let mechanics: ScenarioMechanics

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Vehicle and Checkpoint Systems").font(.headline)
            ForEach(mechanics.vehicles) { vehicle in
                Text("\(vehicle.label): \(vehicle.path.count) route hexes").font(.callout)
            }
            ForEach(mechanics.explosives) { hazard in
                Text("\(hazard.label): \(hazard.abstractEffect)").font(.callout)
            }
            ForEach(mechanics.checkpoints) { checkpoint in
                Text("\(checkpoint.label): alarm turn \(checkpoint.alarmTurn)").font(.callout)
            }
            ForEach(mechanics.aircraft) { aircraft in
                Text("\(aircraft.label): turns \(aircraft.entryTurn)-\(aircraft.exitTurn), \(aircraft.altitudeBand) lane").font(.callout)
            }
            ForEach(mechanics.indirectFire) { fire in
                Text("\(fire.label): warning T\(fire.warningTurn), impact T\(fire.impactTurn)").font(.callout)
            }
            ForEach(mechanics.structures) { structure in
                Text("\(structure.label): health \(structure.health), armor \(structure.armor)").font(.callout)
            }
        }
    }
}

struct EventLogView: View {
    let result: RegressionResult

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Regression Preview").font(.headline)
            Text("\(result.outcome), \(result.turns) turns, \(result.events.count) events")
                .foregroundStyle(.secondary)
            ForEach(result.events.prefix(12)) { event in
                Text("T\(event.turn) \(event.phase): \(event.summary)")
                    .font(.caption)
                    .monospacedDigit()
            }
        }
    }
}

struct PlayModeView: View {
    @EnvironmentObject private var store: ZombieAppStore
    @State private var confirmAbandon = false
    let scenario: ZombieScenario
    let game: PlayableGameState

    var body: some View {
        let legalMoves = store.legalMoves(for: scenario)
        let legalTargets = store.legalTargets(for: scenario)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Play Mode").font(.headline)
                Spacer()
                HStack(spacing: 10) {
                    Text("Turn \(game.turn) - \(game.phase.rawValue) - \(game.difficulty.title) AI")
                    Text("Seed \(game.seed)")
                        .monospacedDigit()
                    Button {
                        store.copySeed(game.seed)
                    } label: {
                        Label("Copy Seed", systemImage: "doc.on.doc")
                    }
                    .labelStyle(.iconOnly)
                    Button {
                        store.copyPlayLogExport(for: scenario)
                    } label: {
                        Label("Copy Log", systemImage: "doc.text")
                    }
                    .disabled(game.events.isEmpty)
                    Button {
                        store.copyPlaySummary(for: scenario)
                    } label: {
                        Label("Copy Summary", systemImage: "doc.plaintext")
                    }
                }
                .foregroundStyle(.secondary)
            }

            Text(PlayableGameEngine.objectiveBriefing(for: scenario, humanSide: game.humanSide))
                .font(.callout)
                .foregroundStyle(.secondary)

            Text("Active Actor: \(selectedActor.map { actorName($0.id) } ?? "None") - Remaining \(game.remainingHumanActorIDs.map(actorName).joined(separator: ", "))")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Cancel before commit; movement and dice actions are final.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let outcome = game.outcome {
                Text("Outcome: \(outcome)")
                    .fontWeight(.semibold)
            }

            if scenario.sensitivityTags.contains("fictional-training") {
                TutorialStepsView(scenario: scenario, game: game)
            }

            if let playError = store.playError {
                Text(playError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack(alignment: .top, spacing: 20) {
                PlayBoardView(
                    scenario: scenario,
                    game: game,
                    legalMoves: legalMoves,
                    legalTargets: legalTargets
                )
                .frame(maxWidth: 420)

                VStack(alignment: .leading, spacing: 8) {
                    Picker("Actor", selection: Binding(
                        get: { game.selectedActorID ?? "" },
                        set: { store.selectActor($0.isEmpty ? nil : $0) }
                    )) {
                        Text("Select actor").tag("")
                        ForEach(game.actors.filter { $0.side == game.humanSide && $0.active && !$0.acted }) { actor in
                            Text(actorName(actor.id)).tag(actor.id)
                        }
                    }
                    .frame(maxWidth: 280)

                    HStack(spacing: 8) {
                        Button {
                            store.selectPlayAction(.move, in: scenario)
                        } label: {
                            Label("Move", systemImage: "figure.walk")
                        }
                        .disabled(game.phase != .humanActivation)

                        Button {
                            store.selectPlayAction(.attack, in: scenario)
                        } label: {
                            Label("Attack", systemImage: "scope")
                        }
                        .disabled(game.phase != .humanActivation)

                        Button {
                            store.waitSelectedActor(in: scenario)
                        } label: {
                            Label("Wait", systemImage: "pause.fill")
                        }
                        .disabled(!selectedActorCanAct)

                        Button {
                            store.endTurn(in: scenario)
                        } label: {
                            Label("End Turn", systemImage: "forward.end.fill")
                        }
                        .disabled(game.phase != .humanActivation)

                        Button {
                            store.cancelPlaySelection()
                        } label: {
                            Label("Cancel", systemImage: "xmark.circle")
                        }

                        Button(role: .destructive) {
                            confirmAbandon = true
                        } label: {
                            Label("Abandon", systemImage: "trash")
                        }
                    }
                    .labelStyle(.titleAndIcon)

                    if let selected = selectedActor {
                        ActorInspectorView(scenario: scenario, actor: selected)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(store.selectedPlayAction == .move ? "Move" : "Attack")
                            .font(.subheadline)
                            .fontWeight(.semibold)

                        if store.selectedPlayAction == .move {
                            if legalMoves.isEmpty {
                                Text("No legal move selected.").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("\(legalMoves.count) reachable hexes. Click an outlined hex on the map.")
                                    .font(.caption)
                                Text(scenario.map.movement.notes)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            if legalTargets.isEmpty {
                                Text("No legal target selected.").font(.caption).foregroundStyle(.secondary)
                            } else {
                                ForEach(legalTargets) { target in
                                    Button(actorName(target.id)) {
                                        store.attackSelectedTarget(target.id, in: scenario)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Play Log").font(.subheadline).fontWeight(.semibold)
                    Spacer()
                    Picker("Log Filter", selection: $store.selectedPlayLogFilter) {
                        ForEach(PlayLogFilter.allCases) { filter in
                            Text(filter.title).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 420)
                }
                ForEach(store.filteredEvents(for: game).suffix(12)) { event in
                    Text("T\(event.turn) \(event.phase): \(event.summary)")
                        .font(.caption)
                        .monospacedDigit()
                }
            }
        }
        .padding(14)
        .background(Color.black.opacity(0.05))
        .confirmationDialog("Abandon this Play Mode run?", isPresented: $confirmAbandon, titleVisibility: .visible) {
            Button("Abandon Run", role: .destructive) {
                store.abandonActiveGame()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var selectedActor: PlayableActorState? {
        guard let selectedActorID = game.selectedActorID else {
            return nil
        }
        return game.actors.first { $0.id == selectedActorID }
    }

    private var selectedActorCanAct: Bool {
        guard let selectedActor else {
            return false
        }
        return game.phase == .humanActivation && selectedActor.side == game.humanSide && selectedActor.active && !selectedActor.acted
    }

    private func actorName(_ id: String) -> String {
        scenario.actors.first { $0.id == id }?.name ?? id
    }

    private func sideName(_ side: ForceSide) -> String {
        scenario.forces.first { $0.side == side }?.name ?? side.rawValue.capitalized
    }

}

struct AbstractPlayModeView: View {
    @EnvironmentObject private var store: ZombieAppStore
    @State private var confirmAbandon = false
    let scenario: ZombieScenario
    let game: AbstractPlayableGameState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Abstract Play Mode").font(.headline)
                Spacer()
                HStack(spacing: 10) {
                    Text("Turn \(game.turn) - \(game.phase.rawValue) - Seed \(game.seed)")
                        .monospacedDigit()
                    Button {
                        store.copySeed(game.seed)
                    } label: {
                        Label("Copy Seed", systemImage: "doc.on.doc")
                    }
                    .labelStyle(.iconOnly)
                    Button {
                        store.copyPlayLogExport(for: scenario)
                    } label: {
                        Label("Copy Log", systemImage: "doc.text")
                    }
                    .disabled(game.events.isEmpty)
                    Button {
                        store.copyPlaySummary(for: scenario)
                    } label: {
                        Label("Copy Summary", systemImage: "doc.plaintext")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Text(PlayableAbstractEngine.sideBriefing(for: scenario, humanSide: game.humanSide))
                .font(.callout)
                .foregroundStyle(.secondary)

            Text(PlayableAbstractEngine.availability(scenario))
                .font(.caption)
                .foregroundStyle(.secondary)

            if let outcome = game.outcome {
                Text("Outcome: \(outcome)")
                    .fontWeight(.semibold)
            }

            if let playError = store.playError {
                Text(playError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 8) {
                Button {
                    store.applyAbstract(.advanceRoute, in: scenario)
                } label: {
                    Label("Advance Route", systemImage: "arrow.right.circle")
                }
                .disabled(!PlayableAbstractEngine.commandAvailable(.advanceRoute, in: game, scenario: scenario))

                Button {
                    store.applyAbstract(.hold, in: scenario)
                } label: {
                    Label("Hold", systemImage: "pause.fill")
                }
                .disabled(!PlayableAbstractEngine.commandAvailable(.hold, in: game, scenario: scenario))

                Button {
                    store.applyAbstract(.react, in: scenario)
                } label: {
                    Label("React", systemImage: "exclamationmark.triangle")
                }
                .disabled(!PlayableAbstractEngine.commandAvailable(.react, in: game, scenario: scenario))

                Button {
                    store.applyAbstract(.resolve, in: scenario)
                } label: {
                    Label("Resolve", systemImage: "checkmark.circle")
                }
                .disabled(!PlayableAbstractEngine.commandAvailable(.resolve, in: game, scenario: scenario))

                Button(role: .destructive) {
                    confirmAbandon = true
                } label: {
                    Label("Abandon", systemImage: "trash")
                }
            }
            .labelStyle(.titleAndIcon)

            HStack(alignment: .top, spacing: 20) {
                ScenarioBoardView(scenario: scenario)
                    .frame(maxWidth: 420)

                VStack(alignment: .leading, spacing: 10) {
                    if !scenario.mechanics.vehicles.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Route State").font(.subheadline).fontWeight(.semibold)
                            ForEach(scenario.mechanics.vehicles) { vehicle in
                                Text("\(vehicle.label): \(routeStatus(for: vehicle))")
                                    .font(.caption)
                                    .monospacedDigit()
                            }
                        }
                    }

                    if !scenario.mechanics.checkpoints.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Checkpoint Alarms").font(.subheadline).fontWeight(.semibold)
                            ForEach(scenario.mechanics.checkpoints) { checkpoint in
                                Text("\(checkpoint.label): \(game.alarmedCheckpointIDs.contains(checkpoint.id) ? "Alarmed" : "Alarm T\(checkpoint.alarmTurn)")")
                                    .font(.caption)
                            }
                        }
                    }

                    if !scenario.mechanics.aircraft.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Aircraft Markers").font(.subheadline).fontWeight(.semibold)
                            ForEach(scenario.mechanics.aircraft) { lane in
                                Text("\(lane.label): T\(lane.entryTurn)-\(lane.exitTurn), \(damageLabel(game.aircraftDamageStates[lane.id, default: .undamaged]))\(aircraftPointText(for: lane))")
                                    .font(.caption)
                                    .monospacedDigit()
                            }
                        }
                    }

                    if !scenario.mechanics.indirectFire.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Warning Markers").font(.subheadline).fontWeight(.semibold)
                            ForEach(scenario.mechanics.indirectFire) { fire in
                                Text("\(fire.label): \(indirectStatus(for: fire))")
                                    .font(.caption)
                                    .monospacedDigit()
                            }
                        }
                    }

                    if !game.structureHealth.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Damage State").font(.subheadline).fontWeight(.semibold)
                            ForEach(game.structureHealth.keys.sorted(), id: \.self) { id in
                                Text("\(structureLabel(id)): health \(game.structureHealth[id] ?? 0)")
                                    .font(.caption)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Play Log").font(.subheadline).fontWeight(.semibold)
                ForEach(game.events.suffix(12)) { event in
                    Text("T\(event.turn) \(event.phase): \(event.summary)")
                        .font(.caption)
                        .monospacedDigit()
                }
            }
        }
        .padding(14)
        .background(Color.black.opacity(0.05))
        .confirmationDialog("Abandon this Play Mode run?", isPresented: $confirmAbandon, titleVisibility: .visible) {
            Button("Abandon Run", role: .destructive) {
                store.abandonActiveGame()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func routeStatus(for vehicle: VehicleRoute) -> String {
        if game.damagedVehicleIDs.contains(vehicle.id) {
            return "Damaged"
        }
        let progress = game.routeProgress[vehicle.id, default: 0]
        if progress >= vehicle.path.count {
            return "Complete \(progress)/\(vehicle.path.count)"
        }
        guard progress > 0, !vehicle.path.isEmpty else {
            return "Ready 0/\(vehicle.path.count)"
        }
        let point = vehicle.path[min(progress - 1, vehicle.path.count - 1)]
        return "Marker \(point.id) \(progress)/\(vehicle.path.count)"
    }

    private func aircraftPointText(for lane: AircraftLane) -> String {
        guard lane.entryTurn <= game.turn, game.turn <= lane.exitTurn, !lane.path.isEmpty else {
            return ""
        }
        let index = min(max(game.turn - lane.entryTurn, 0), lane.path.count - 1)
        return " at \(lane.path[index].id)"
    }

    private func indirectStatus(for fire: IndirectFirePlan) -> String {
        if game.resolvedImpactIDs.contains(fire.id) {
            return "Resolved"
        }
        if game.turn < fire.warningTurn {
            return "Warning T\(fire.warningTurn), impact T\(fire.impactTurn)"
        }
        if game.turn < fire.impactTurn {
            return "Warning active, impact T\(fire.impactTurn)"
        }
        return "Impact due"
    }

    private func structureLabel(_ id: String) -> String {
        if let structure = scenario.mechanics.structures.first(where: { $0.id == id }) {
            return structure.label
        }
        if let checkpoint = scenario.mechanics.checkpoints.first(where: { $0.id == id }) {
            return checkpoint.label
        }
        return id
    }

    private func damageLabel(_ state: AircraftDamageState) -> String {
        state.rawValue.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

struct TutorialStepsView: View {
    @EnvironmentObject private var store: ZombieAppStore
    let scenario: ZombieScenario
    let game: PlayableGameState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Tutorial Steps")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Spacer()
                Button {
                    store.completeTutorialRun(in: scenario)
                } label: {
                    Label("Complete Tutorial", systemImage: "checkmark.circle")
                }
            }
            Text(stepText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(Color.black.opacity(0.04))
    }

    private var stepText: String {
        if game.outcome != nil {
            return "Tutorial complete: review the outcome and play log."
        }
        if game.selectedActorID == nil {
            return "Step 1: choose an actor."
        }
        if !game.events.contains(where: { $0.phase == "move" }) {
            return "Step 2: choose Move and select a highlighted cell."
        }
        if !game.events.contains(where: { $0.phase == "attack" }) {
            return "Step 3: choose Attack when a target is highlighted, or Wait to spend the activation."
        }
        if !game.events.contains(where: { $0.phase == "wait" }) {
            return "Step 4: use Wait with a remaining actor."
        }
        if !game.events.contains(where: { $0.phase.hasPrefix("ai-") }) {
            return "Step 5: end the turn to let AI resolve."
        }
        return "Step 6: continue until the outcome appears."
    }
}

struct ActorInspectorView: View {
    let scenario: ZombieScenario
    let actor: PlayableActorState

    var body: some View {
        if let scenarioActor = scenario.actors.first(where: { $0.id == actor.id }) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Actor Inspector")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text(scenarioActor.name)
                    .fontWeight(.semibold)
                Text("Status \(PlayableGameEngine.actorStatus(actor))")
                    .font(.caption)
                Text("Weapon \(displayName(scenarioActor.weapon.rawValue))")
                    .font(.caption)
                Text("Role \(displayName(scenarioActor.role.rawValue))")
                    .font(.caption)
                Text("Stats \(statsText(scenarioActor.stats))")
                    .font(.caption)
                    .monospacedDigit()
                Text("Skills \(scenarioActor.skills.map(displayName).joined(separator: ", "))")
                    .font(.caption)
                Text("Wounds \(actor.wounds.total), clips \(actor.clips), rounds \(actor.roundsInClip)")
                    .font(.caption)
                    .monospacedDigit()
            }
            .foregroundStyle(.primary)
        }
    }

    private func statsText(_ stats: [String: Int]) -> String {
        stats.keys.sorted().map { "\($0) \(stats[$0] ?? 0)" }.joined(separator: ", ")
    }

    private func displayName(_ rawValue: String) -> String {
        rawValue.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

struct PlayBoardView: View {
    @EnvironmentObject private var store: ZombieAppStore
    let scenario: ZombieScenario
    let game: PlayableGameState
    let legalMoves: [GridPoint]
    let legalTargets: [PlayableActorState]

    var body: some View {
        let movePoints = store.selectedPlayAction == .move ? Set(legalMoves) : []
        let targetIDs = store.selectedPlayAction == .attack ? Set(legalTargets.map(\.id)) : []
        VStack(alignment: .leading, spacing: 6) {
            HexMapView(map: scenario.map, blueLabel: "Your side", redLabel: "Opponent") { point in
                Button { activate(point, movePoints: movePoints, targetIDs: targetIDs) } label: {
                    HexTerrainTile(map: scenario.map, point: point, objective: scenario.objective.point == point)
                        .overlay {
                            if movePoints.contains(point) {
                                HexTileShape().stroke(Color.cyan, lineWidth: 2)
                                Circle().fill(Color.cyan).padding(7)
                            }
                            if game.moveTarget == point {
                                HexTileShape().stroke(Color.white, lineWidth: 2)
                            }
                            if let actor = actor(at: point) {
                                Circle().fill(actor.side == game.humanSide ? Color.blue : Color.red)
                                    .overlay(Circle().stroke(.white, lineWidth: 1)).padding(3)
                                if game.selectedActorID == actor.id {
                                    HexTileShape().stroke(Color.white, lineWidth: 2.5)
                                }
                                if targetIDs.contains(actor.id) {
                                    HexTileShape().stroke(Color.yellow, lineWidth: 2.5)
                                }
                                if actor.acted {
                                    Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                                }
                            }
                        }
                        .contentShape(HexTileShape())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("play-hex-\(point.x)-\(point.y)")
                .accessibilityLabel(accessibilityLabel(for: point, movePoints: movePoints, targetIDs: targetIDs))
                .disabled(!canActivate(point, movePoints: movePoints, targetIDs: targetIDs))
            }
            Text("Select a unit, then click an outlined hex to move. 6 movement points per activation.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func actor(at point: GridPoint) -> PlayableActorState? {
        game.actors.first { $0.position == point && $0.active }
    }

    private func canActivate(_ point: GridPoint, movePoints: Set<GridPoint>, targetIDs: Set<String>) -> Bool {
        guard game.phase == .humanActivation, !game.finished else { return false }
        if let actor = actor(at: point) {
            return (actor.side == game.humanSide && !actor.acted) || targetIDs.contains(actor.id)
        }
        return movePoints.contains(point)
    }

    private func activate(_ point: GridPoint, movePoints: Set<GridPoint>, targetIDs: Set<String>) {
        if let actor = actor(at: point) {
            if targetIDs.contains(actor.id) {
                store.attackSelectedTarget(actor.id, in: scenario)
            } else if actor.side == game.humanSide && !actor.acted {
                store.selectActor(actor.id)
            }
        } else if movePoints.contains(point) {
            store.moveSelectedActor(to: point, in: scenario)
        }
    }

    private func accessibilityLabel(for point: GridPoint, movePoints: Set<GridPoint>, targetIDs: Set<String>) -> String {
        let terrain = HexTerrain.at(point, in: scenario.map).rawValue
        if movePoints.contains(point) { return "Move to \(terrain) hex \(point.id)" }
        if let actor = actor(at: point) {
            let name = scenario.actors.first { $0.id == actor.id }?.name ?? actor.id
            return "\(targetIDs.contains(actor.id) ? "Attack" : "Select") \(name), \(terrain) hex \(point.id)"
        }
        return "\(terrain) hex \(point.id)"
    }
}

extension ZombieScenario {
    var hasVisibleMechanics: Bool {
        !mechanics.vehicles.isEmpty ||
            !mechanics.explosives.isEmpty ||
            !mechanics.checkpoints.isEmpty ||
            !mechanics.aircraft.isEmpty ||
            !mechanics.indirectFire.isEmpty ||
            !mechanics.structures.isEmpty
    }
}
