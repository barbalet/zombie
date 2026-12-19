import Foundation

public enum ScenarioTier: String, Codable, CaseIterable, Identifiable {
    case early
    case vehicle
    case checkpoint
    case aircraft
    case mortar
    case deferred
    case excluded

    public var id: String { rawValue }
}

public enum ForceSide: String, Codable, CaseIterable, Hashable, Identifiable {
    case player
    case opponent

    public var id: String { rawValue }
}

public enum ActorRole: String, Codable, CaseIterable {
    case rifleman
    case gunner
    case scout
    case commander
    case driver
    case sentry
    case support
}

public enum WeaponKind: String, Codable, CaseIterable {
    case rifle
    case submachineGun = "submachine_gun"
    case sniperRifle = "sniper_rifle"
    case shotgun
    case machineGun = "machine_gun"
    case heavyMachineGun = "heavy_machine_gun"
    case grenade
    case explosive
    case mortar
    case rocket
    case flamethrower
    case none

    public var isExplosive: Bool {
        switch self {
        case .explosive, .mortar, .rocket, .grenade:
            return true
        default:
            return false
        }
    }
}

public enum TerrainTag: String, Codable, CaseIterable {
    case road
    case lane
    case field
    case hedge
    case wall
    case building
    case checkpoint
    case base
    case border
    case river
    case rail
    case cover
    case elevation
    case protected
    case exit
    case objective
    case helipad
}

public struct GridPoint: Codable, Hashable, Identifiable {
    public var x: Int
    public var y: Int

    public var id: String { "\(x),\(y)" }

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }

    /// Pointy-top, odd-row offset hexes. Odd rows are shifted half a hex right.
    public var neighbors: [GridPoint] {
        let left = x - (y & 1 == 0 ? 1 : 0)
        return [
            GridPoint(x: x - 1, y: y), GridPoint(x: x + 1, y: y),
            GridPoint(x: left, y: y - 1), GridPoint(x: left + 1, y: y - 1),
            GridPoint(x: left, y: y + 1), GridPoint(x: left + 1, y: y + 1)
        ]
    }

    public func distance(to other: GridPoint) -> Int {
        let q = x - (y - (y & 1)) / 2
        let otherQ = other.x - (other.y - (other.y & 1)) / 2
        let dq = q - otherQ
        let dr = y - other.y
        return (abs(dq) + abs(dr) + abs(dq + dr)) / 2
    }

    public func step(toward other: GridPoint) -> GridPoint {
        guard self != other else { return self }
        return neighbors.min {
            let left = $0.distance(to: other), right = $1.distance(to: other)
            return left == right ? $0.id < $1.id : left < right
        } ?? self
    }

    /// Anchor inside the four small hexes replacing a legacy square map cell.
    public var subdividedHex: GridPoint { GridPoint(x: x * 2 + 1, y: y * 2 + 1) }
}

public enum MapTopology: String, Codable {
    case hexOddR = "hex-odd-r"
}

public struct ScenarioSource: Codable, Equatable {
    public var title: String
    public var wikipedia: URL
    public var accessed: String
    public var confidence: String
    public var notes: String
}

public struct ScenarioObjective: Codable, Equatable {
    public var kind: String
    public var point: GridPoint
    public var description: String
    public var turnLimit: Int
}

public struct ScenarioMapCell: Codable, Equatable {
    public var point: GridPoint
    public var tags: [TerrainTag]
}

public struct ScenarioMovementProfile: Codable, Equatable {
    public var defaultCost: Int
    public var roadCost: Int
    public var coverCost: Int
    public var blockedTags: [TerrainTag]
    public var notes: String

    public static let standard = ScenarioMovementProfile(
        defaultCost: 2,
        roadCost: 1,
        coverCost: 3,
        blockedTags: [.wall, .river, .protected],
        notes: "Each activation has 6 movement points. Roads cost 1; fields cost 2; vegetation and buildings cost 3. Walls, rivers, and protected hexes block movement."
    )

    public init(defaultCost: Int, roadCost: Int, coverCost: Int, blockedTags: [TerrainTag], notes: String) {
        self.defaultCost = defaultCost
        self.roadCost = roadCost
        self.coverCost = coverCost
        self.blockedTags = blockedTags
        self.notes = notes
    }
}

public struct ScenarioMap: Codable, Equatable {
    public static let movementBudget = 6
    public var topology: MapTopology
    public var width: Int
    public var height: Int
    public var cellYards: Int
    public var cells: [ScenarioMapCell]
    public var protectedCells: [GridPoint]
    public var movement: ScenarioMovementProfile
    public var notes: String

    enum CodingKeys: String, CodingKey {
        case topology
        case width
        case height
        case cellYards
        case cells
        case protectedCells
        case movement
        case notes
    }

    public init(
        width: Int,
        height: Int,
        cellYards: Int,
        cells: [ScenarioMapCell],
        protectedCells: [GridPoint],
        movement: ScenarioMovementProfile = .standard,
        topology: MapTopology = .hexOddR,
        notes: String
    ) {
        self.width = width
        self.height = height
        self.cellYards = cellYards
        self.cells = cells
        self.protectedCells = protectedCells
        self.movement = movement
        self.topology = topology
        self.notes = notes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        topology = try container.decodeIfPresent(MapTopology.self, forKey: .topology) ?? .hexOddR
        width = try container.decode(Int.self, forKey: .width)
        height = try container.decode(Int.self, forKey: .height)
        cellYards = try container.decode(Int.self, forKey: .cellYards)
        cells = try container.decode([ScenarioMapCell].self, forKey: .cells)
        protectedCells = try container.decodeIfPresent([GridPoint].self, forKey: .protectedCells) ?? []
        movement = try container.decodeIfPresent(ScenarioMovementProfile.self, forKey: .movement) ?? .standard
        notes = try container.decode(String.self, forKey: .notes)
    }

    public var blockedCells: Set<GridPoint> {
        let blockedTags = Set(movement.blockedTags)
        return Set(cells.filter { !blockedTags.isDisjoint(with: Set($0.tags)) }.map(\.point))
    }

    public var coverCells: Set<GridPoint> {
        Set(cells.filter { providesCover(at: $0.point) }.map(\.point))
    }

    public var protectedCellSet: Set<GridPoint> {
        Set(protectedCells + cells.filter { $0.tags.contains(.protected) }.map(\.point))
    }

    public func contains(_ point: GridPoint) -> Bool {
        point.x >= 0 && point.y >= 0 && point.x < width && point.y < height
    }

    public func providesCover(at point: GridPoint) -> Bool {
        tags(at: point).contains { [.cover, .hedge, .wall, .building, .base, .checkpoint].contains($0) }
    }

    public func isProtected(_ point: GridPoint) -> Bool {
        protectedCells.contains(point) || tags(at: point).contains(.protected)
    }

    public func tags(at point: GridPoint) -> [TerrainTag] {
        // Materialized maps are dense and row-major; retain sparse-map compatibility.
        let index = point.y * width + point.x
        if contains(point), cells.indices.contains(index), cells[index].point == point {
            return cells[index].tags
        }
        return cells.first { $0.point == point }?.tags ?? [.field]
    }

    public func movementCost(at point: GridPoint) -> Int? {
        guard contains(point), !protectedCells.contains(point) else {
            return nil
        }

        let tags = tags(at: point)
        guard !tags.contains(.protected), !tags.contains(where: movement.blockedTags.contains) else { return nil }
        if tags.contains(.road) || tags.contains(.lane) || tags.contains(.rail) || tags.contains(.exit) {
            return movement.roadCost
        }
        if tags.contains(.cover) || tags.contains(.hedge) || tags.contains(.elevation) || tags.contains(.building) || tags.contains(.base) || tags.contains(.checkpoint) {
            return movement.coverCost
        }
        return movement.defaultCost
    }

    public func neighbors(of point: GridPoint) -> [GridPoint] {
        point.neighbors.filter(contains)
    }

    /// Least-cost paths across six shared edges; blocked and occupied hexes cannot be crossed.
    public func movementPaths(from start: GridPoint, budget: Int = ScenarioMap.movementBudget, occupied: Set<GridPoint> = []) -> [GridPoint: [GridPoint]] {
        guard contains(start), budget > 0 else { return [:] }
        var costs = [start: 0]
        var paths = [start: [GridPoint]()] // Paths exclude the starting hex.
        var frontier = [start]
        while !frontier.isEmpty {
            let index = frontier.indices.min {
                let left = frontier[$0], right = frontier[$1]
                return costs[left]! == costs[right]! ? left.id < right.id : costs[left]! < costs[right]!
            }!
            let current = frontier.remove(at: index)
            for next in neighbors(of: current) where !occupied.contains(next) {
                guard let stepCost = movementCost(at: next) else { continue }
                let cost = costs[current]! + stepCost
                if cost <= budget && cost < costs[next, default: Int.max] {
                    costs[next] = cost
                    paths[next] = paths[current]! + [next]
                    if !frontier.contains(next) { frontier.append(next) }
                }
            }
        }
        paths.removeValue(forKey: start)
        return paths
    }
}

public struct ScenarioMapFile: Codable, Equatable {
    public var schemaVersion: Int
    public var topology: MapTopology
    public var scenarioID: String
    public var width: Int
    public var height: Int
    public var cellYards: Int
    public var legend: [String: [TerrainTag]]
    public var rows: [String]
    public var protectedCells: [GridPoint]
    public var movement: ScenarioMovementProfile
    public var notes: String

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case topology
        case scenarioID
        case width
        case height
        case cellYards
        case legend
        case rows
        case protectedCells
        case movement
        case notes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        topology = try container.decodeIfPresent(MapTopology.self, forKey: .topology) ?? .hexOddR
        scenarioID = try container.decode(String.self, forKey: .scenarioID)
        width = try container.decode(Int.self, forKey: .width)
        height = try container.decode(Int.self, forKey: .height)
        cellYards = try container.decode(Int.self, forKey: .cellYards)
        legend = try container.decode([String: [TerrainTag]].self, forKey: .legend)
        rows = try container.decode([String].self, forKey: .rows)
        protectedCells = try container.decodeIfPresent([GridPoint].self, forKey: .protectedCells) ?? []
        movement = try container.decodeIfPresent(ScenarioMovementProfile.self, forKey: .movement) ?? .standard
        notes = try container.decode(String.self, forKey: .notes)
    }

    public func materializedMap(expectedScenarioID: String) throws -> ScenarioMap {
        guard schemaVersion == 1 || schemaVersion == 2 else {
            throw ScenarioMapFileError.invalidSchemaVersion(scenarioID)
        }
        guard scenarioID == expectedScenarioID else {
            throw ScenarioMapFileError.scenarioMismatch(expected: expectedScenarioID, actual: scenarioID)
        }
        guard rows.count == height else {
            throw ScenarioMapFileError.invalidHeight(scenarioID)
        }

        var cells: [ScenarioMapCell] = []
        for (y, row) in rows.enumerated() {
            let symbols = row.map { String($0) }
            guard symbols.count == width else {
                throw ScenarioMapFileError.invalidWidth(scenarioID, row: y)
            }
            for (x, symbol) in symbols.enumerated() {
                guard let tags = legend[symbol] else {
                    throw ScenarioMapFileError.unknownSymbol(scenarioID, symbol: symbol)
                }
                if !tags.isEmpty {
                    cells.append(ScenarioMapCell(point: GridPoint(x: x, y: y), tags: tags))
                }
            }
        }

        return ScenarioMap(
            width: width,
            height: height,
            cellYards: cellYards,
            cells: cells,
            protectedCells: protectedCells,
            movement: movement,
            topology: topology,
            notes: notes
        )
    }
}

public enum ScenarioMapFileError: Error, CustomStringConvertible {
    case invalidSchemaVersion(String)
    case scenarioMismatch(expected: String, actual: String)
    case invalidHeight(String)
    case invalidWidth(String, row: Int)
    case unknownSymbol(String, symbol: String)

    public var description: String {
        switch self {
        case .invalidSchemaVersion(let scenarioID):
            return "Map file for \(scenarioID) must use schemaVersion 1 or 2."
        case .scenarioMismatch(let expected, let actual):
            return "Map file scenario mismatch: expected \(expected), found \(actual)."
        case .invalidHeight(let scenarioID):
            return "Map file for \(scenarioID) has the wrong number of rows."
        case .invalidWidth(let scenarioID, let row):
            return "Map file for \(scenarioID) has the wrong width at row \(row)."
        case .unknownSymbol(let scenarioID, let symbol):
            return "Map file for \(scenarioID) uses unknown symbol \(symbol)."
        }
    }
}

public struct ScenarioActor: Codable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var side: ForceSide
    public var role: ActorRole
    public var position: GridPoint
    public var weapon: WeaponKind
    public var stats: [String: Int]
    public var skills: [String]
    public var sourceNote: String
}

public struct ScenarioForce: Codable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var side: ForceSide
    public var unit: String
    public var sourceNote: String
}

public struct VehicleRoute: Codable, Identifiable, Equatable {
    public var id: String
    public var side: ForceSide
    public var label: String
    public var path: [GridPoint]
    public var armor: Int
    public var passengers: [String]
    public var sourceNote: String
}

public struct ExplosiveHazard: Codable, Identifiable, Equatable {
    public var id: String
    public var label: String
    public var point: GridPoint
    public var radius: Int
    public var trigger: String
    public var abstractEffect: String
    public var sourceNote: String
}

public struct CheckpointStructure: Codable, Identifiable, Equatable {
    public var id: String
    public var label: String
    public var point: GridPoint
    public var armor: Int
    public var alarmTurn: Int
    public var sourceNote: String
}

public enum AircraftDamageState: String, Codable, CaseIterable {
    case undamaged
    case suppressed
    case damaged
    case downed
    case exited
}

public struct AircraftLane: Codable, Identifiable, Equatable {
    public var id: String
    public var side: ForceSide
    public var label: String
    public var path: [GridPoint]
    public var altitudeBand: String
    public var entryTurn: Int
    public var exitTurn: Int
    public var damageThreshold: Int
    public var sourceNote: String
}

public struct IndirectFirePlan: Codable, Identifiable, Equatable {
    public var id: String
    public var side: ForceSide
    public var label: String
    public var setupTurn: Int
    public var warningTurn: Int
    public var impactTurn: Int
    public var target: GridPoint
    public var scatter: [GridPoint]
    public var radius: Int
    public var abstractEffect: String
    public var sourceNote: String
}

public struct StructureState: Codable, Identifiable, Equatable {
    public var id: String
    public var label: String
    public var point: GridPoint
    public var armor: Int
    public var health: Int
    public var sourceNote: String
}

public struct ScenarioMechanics: Codable, Equatable {
    public var vehicles: [VehicleRoute]
    public var explosives: [ExplosiveHazard]
    public var checkpoints: [CheckpointStructure]
    public var aircraft: [AircraftLane]
    public var indirectFire: [IndirectFirePlan]
    public var structures: [StructureState]
    public var phases: [String]

    enum CodingKeys: String, CodingKey {
        case vehicles
        case explosives
        case checkpoints
        case aircraft
        case indirectFire
        case structures
        case phases
    }

    public init(
        vehicles: [VehicleRoute],
        explosives: [ExplosiveHazard],
        checkpoints: [CheckpointStructure],
        aircraft: [AircraftLane] = [],
        indirectFire: [IndirectFirePlan] = [],
        structures: [StructureState] = [],
        phases: [String]
    ) {
        self.vehicles = vehicles
        self.explosives = explosives
        self.checkpoints = checkpoints
        self.aircraft = aircraft
        self.indirectFire = indirectFire
        self.structures = structures
        self.phases = phases
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        vehicles = try container.decodeIfPresent([VehicleRoute].self, forKey: .vehicles) ?? []
        explosives = try container.decodeIfPresent([ExplosiveHazard].self, forKey: .explosives) ?? []
        checkpoints = try container.decodeIfPresent([CheckpointStructure].self, forKey: .checkpoints) ?? []
        aircraft = try container.decodeIfPresent([AircraftLane].self, forKey: .aircraft) ?? []
        indirectFire = try container.decodeIfPresent([IndirectFirePlan].self, forKey: .indirectFire) ?? []
        structures = try container.decodeIfPresent([StructureState].self, forKey: .structures) ?? []
        phases = try container.decodeIfPresent([String].self, forKey: .phases) ?? []
    }
}

public struct DataConfidence: Codable, Equatable {
    public var roster: String
    public var map: String
    public var weapons: String
    public var timing: String

    public init(roster: String, map: String, weapons: String, timing: String) {
        self.roster = roster
        self.map = map
        self.weapons = weapons
        self.timing = timing
    }

    public static func from(sourceConfidence: String) -> DataConfidence {
        DataConfidence(roster: sourceConfidence, map: sourceConfidence, weapons: sourceConfidence, timing: sourceConfidence)
    }
}

public struct ZombieScenario: Codable, Identifiable, Equatable {
    public var schemaVersion: Int
    public var id: String
    public var title: String
    public var date: String
    public var place: String
    public var tier: ScenarioTier
    public var playable: Bool
    public var forces: [ScenarioForce]
    public var actors: [ScenarioActor]
    public var mapFile: String?
    public var map: ScenarioMap
    public var objective: ScenarioObjective
    public var mechanics: ScenarioMechanics
    public var source: ScenarioSource
    public var sensitivityTags: [String]
    public var dataConfidence: DataConfidence
    public var scopeWarning: String
    public var collections: [String]
    public var implementationNotes: String

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case title
        case date
        case place
        case tier
        case playable
        case forces
        case actors
        case mapFile
        case map
        case objective
        case mechanics
        case source
        case sensitivityTags
        case dataConfidence
        case scopeWarning
        case collections
        case implementationNotes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        date = try container.decode(String.self, forKey: .date)
        place = try container.decode(String.self, forKey: .place)
        tier = try container.decode(ScenarioTier.self, forKey: .tier)
        playable = try container.decode(Bool.self, forKey: .playable)
        forces = try container.decode([ScenarioForce].self, forKey: .forces)
        actors = try container.decode([ScenarioActor].self, forKey: .actors)
        mapFile = try container.decodeIfPresent(String.self, forKey: .mapFile)
        map = try container.decode(ScenarioMap.self, forKey: .map)
        objective = try container.decode(ScenarioObjective.self, forKey: .objective)
        mechanics = try container.decode(ScenarioMechanics.self, forKey: .mechanics)
        source = try container.decode(ScenarioSource.self, forKey: .source)
        sensitivityTags = try container.decode([String].self, forKey: .sensitivityTags)
        dataConfidence = try container.decodeIfPresent(DataConfidence.self, forKey: .dataConfidence) ?? DataConfidence.from(sourceConfidence: source.confidence)
        scopeWarning = try container.decodeIfPresent(String.self, forKey: .scopeWarning) ?? ZombieScenario.defaultScopeWarning(tier: tier, tags: sensitivityTags)
        collections = try container.decodeIfPresent([String].self, forKey: .collections) ?? ZombieScenario.defaultCollections(tier: tier, tags: sensitivityTags)
        implementationNotes = try container.decode(String.self, forKey: .implementationNotes)
    }

    static func defaultScopeWarning(tier: ScenarioTier, tags: [String]) -> String {
        if tier == .excluded {
            return "Excluded from Play Mode; retained for source review only."
        }
        if tier == .deferred {
            return "Playable only as high-level source-review abstraction."
        }
        if tags.contains("civilian-risk") {
            return "Civilian presence is represented only as protected noncombat map space."
        }
        if tier == .aircraft || tier == .mortar {
            return "Advanced abstraction: aircraft and indirect-fire effects are represented as high-level timing events."
        }
        return "Playable two-force scenario with neutral historical framing."
    }

    static func defaultCollections(tier: ScenarioTier, tags: [String]) -> [String] {
        var result = ["all", tier.rawValue]
        if tags.contains("protected-zone") {
            result.append("protected-zone")
        }
        if tags.contains("civilian-risk") {
            result.append("civilian-risk-review")
        }
        return result
    }
}

public struct ZombieScenarioCatalog: Codable, Equatable {
    public var schemaVersion: Int
    public var generatedFromPlanCycles: ClosedRange<Int> {
        1...200
    }
    public var scenarios: [ZombieScenario]

    public init(schemaVersion: Int, scenarios: [ZombieScenario]) {
        self.schemaVersion = schemaVersion
        self.scenarios = scenarios
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case scenarios
    }
}

public struct ScenarioValidationIssue: Error, Equatable, CustomStringConvertible {
    public enum Severity: String, Equatable {
        case warning
        case error
    }

    public var scenarioID: String
    public var severity: Severity
    public var message: String

    public var description: String {
        "[\(severity.rawValue)] \(scenarioID): \(message)"
    }
}

public struct ScenarioEvent: Codable, Equatable, Identifiable {
    public var id: Int
    public var turn: Int
    public var phase: String
    public var actor: String
    public var target: String
    public var summary: String
}

public struct RegressionResult: Codable, Equatable {
    public var scenarioID: String
    public var tier: ScenarioTier
    public var outcome: String
    public var turns: Int
    public var events: [ScenarioEvent]
    public var validationErrors: Int
    public var protectedZoneViolations: Int

    public var passed: Bool {
        validationErrors == 0 && protectedZoneViolations == 0 && !events.isEmpty
    }
}
