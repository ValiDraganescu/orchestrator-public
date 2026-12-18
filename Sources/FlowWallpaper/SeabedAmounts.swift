import Foundation

// How many of each thing the Sea Floor has, when the user gives a number of their own instead of one of the menus'
// amounts (A Few, Some, Many): rocks, corals, plants, schools of fish, crabs, sea horses.

/// How many crabs walk on the floor and the rocks (Crabs.swift): the Crabs menu, or any number.
let crabChoices = [(0, "None"), (4, "A Few"), (8, "Some"), (16, "Many")]
let maxCrabs = 60
var seabedCrabs = min(max(Int(ProcessInfo.processInfo.environment["FLOW_CRABS"] ?? "") ?? (flowDefaults.object(forKey: "seabedCrabCount") as? Int ?? 8), 0), maxCrabs)
/// How many sea horses hold on to the kelp (SeaHorses.swift): the Sea Horses menu, or any number.
let horseChoices = [(0, "None"), (3, "A Few"), (6, "Some"), (12, "Many")]
let maxHorses = 40
var seabedHorses = min(max(Int(ProcessInfo.processInfo.environment["FLOW_HORSES"] ?? "") ?? (flowDefaults.object(forKey: "seabedHorses") as? Int ?? 6), 0), maxHorses)
/// The tetras swim in schools of about this many (SeabedShoal.spawn): the Fish menu's amounts are fish, a number
/// of the user's own is schools.
let fishToASchool = 48
let maxSchools = 40
func schools(of fish: Int) -> Int { fish <= 0 ? 0 : max(1, (fish + fishToASchool / 2) / fishToASchool) }

/// A number of the user's own for the rocks, the corals or the plants of a scene: nil while the menu's amount stands.
private func ownNumber(_ key: String, _ variable: String) -> Int? {
    if let n = Int(ProcessInfo.processInfo.environment[variable] ?? "") { return max(n, 0) }
    return (flowDefaults.object(forKey: key) as? Int).flatMap { $0 >= 0 ? $0 : nil }
}
var seabedRockCount: Int? = ownNumber("seabedRockCount", "FLOW_ROCK_COUNT")
var seabedCoralCount: Int? = ownNumber("seabedCoralCount", "FLOW_CORAL_COUNT")
var seabedPlantCount: Int? = ownNumber("seabedPlantCount", "FLOW_PLANT_COUNT")

extension SeabedScene {
    /// So many things, laid out as scatter lays them out for an amount: the least amount that gives that many is
    /// looked for, and what it gives over the number is left out, evenly through the list. Fewer when the scene has
    /// no room for more.
    static func exactly(_ count: Int, _ scatter: (Float) -> [[Float]]) -> [[Float]] {
        guard count > 0 else { return [] }
        var low: Float = 0, high: Float = 1
        var best = scatter(high)
        while best.count < count, high < 12 { low = high; high *= 1.6; best = scatter(high) }
        guard best.count >= count else { return best }
        for _ in 0..<8 {
            let mid = (low + high) / 2, got = scatter(mid)
            if got.count >= count { high = mid; best = got } else { low = mid }
            if best.count == count { break }
        }
        let over = best.count - count, n = best.count
        return over == 0 ? best : best.enumerated().filter { i, _ in (i * over) / n == ((i + 1) * over) / n }.map { $0.element }
    }
    /// The rocks, corals and plants as the settings ask for them: the menu's amount, or the user's number.
    static func rocksWanted(seed: UInt64) -> [[Float]] {
        seabedRockCount.map { n in exactly(min(n, Seabed.maxRocks)) { scatterRocks(seed: seed, amount: $0) } } ?? scatterRocks(seed: seed, amount: seabedRocks)
    }
    func coralsWanted() -> [[Float]] {
        seabedCoralCount.map { n in SeabedScene.exactly(min(n, Seabed.maxCorals)) { scatterCorals(amount: $0) } } ?? scatterCorals(amount: seabedCorals)
    }
    func plantsWanted() -> [[Float]] {
        seabedPlantCount.map { n in SeabedScene.exactly(min(n, Seabed.maxPlants)) { scatterPlants(amount: $0) } } ?? scatterPlants(amount: seabedPlants)
    }
}

extension AppDelegate {
    /// Lays the scene out again after a setting changed: the rocks too, or the corals on them, and always the plants
    /// (which grow on and around both). The same place with more or less in it: no longer the saved scene.
    func layOut(rocks: Bool = false, corals: Bool = false) {
        var s = seabedScene
        if rocks { s.rocks = SeabedScene.rocksWanted(seed: s.seed) }
        if rocks || corals { s.corals = s.coralsWanted() }
        s.plants = s.plantsWanted()
        show(s, named: nil)
    }
    /// A number of the user's own for one of the scene's amounts: kept, or (nil: a menu's amount was chosen) forgotten.
    func keep(_ number: Int?, as key: String) {
        if let number { flowDefaults.set(number, forKey: key) } else { flowDefaults.removeObject(forKey: key) }
    }
    /// What the user typed as a number from 0 to most; says so when it is not one.
    func typed(_ value: String, upTo most: Int, of what: String) -> Int? {
        guard let n = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)), n >= 0 else { notice = "The number of \(what) is a number from 0 to \(most)."; return nil }
        if n > most { notice = "\(most) \(what) is the most there can be." }
        return min(n, most)
    }
}
