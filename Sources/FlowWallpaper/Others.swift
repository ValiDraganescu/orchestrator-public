import Foundation
import simd

// The animals of the Sea Floor that are not fish: the crabs (Crabs.swift) and the sea horses (SeaHorses.swift). They
// are moved on and drawn with the fish (SeabedShoal.update), after them, each kind from its own model; and they are
// there when there are no fish at all.
extension SeabedShoal {
    /// Their models, after the tackle's: the crab, then the sea horse.
    static let crabModels = 1, horseModels = 1
    static var crabModel: Int { 2 + reef.count + tackle }
    static var horseModel: Int { crabModel + crabModels }
    /// Everything that is asked for, as one list: when it changes, all are put in anew.
    var wantedNow: [Int] { [seabedFishing ? 1 : 0, seabedPredator ? 1 : 0, seabedCrabs, seabedHorses] }

    func surveyOthers(_ scene: SeabedScene) { crabs.survey(scene); horses.survey(in: self) }
    func spawnOthers(seed: UInt64) { crabs.spawn(seed: seed); horses.spawn(seabedHorses, seed: seed) }
    func stepOthers(_ dt: Float) { crabs.step(dt); horses.step(dt, in: self) }
    func settleOthers() { crabs.settle(); horses.settle() }
    func writeOthers(into out: inout [SIMD4<Float>], back: Float, time: Double) {
        crabs.write(into: &out, runs: &runs, model: SeabedShoal.crabModel, back: back)
        horses.write(into: &out, runs: &runs, model: SeabedShoal.horseModel, back: back, time: time)
    }

    /// With no fish at all there are still the crabs and the sea horses.
    func onlyOthers(time: Double, scene: SeabedScene) -> (places: [SIMD4<Float>], runs: [(model: Int, from: Int, count: Int)]) {
        guard seabedCrabs > 0 || seabedHorses > 0 else { return ([], []) }
        let wanted = [-1] + wantedNow
        if asked != wanted {
            asked = wanted
            fish = []; was = []; was2 = []; lines = []; big = []; hunt = Hunt()
            clock = time
            spawnOthers(seed: scene.seed)
            for _ in 0..<450 { stepOthers(Float(SeabedShoal.tick)) }
            settleOthers()
            shown = nil
        }
        let gone = time - clock
        if abs(gone) > 0.5 {
            clock = time
            if gone > 0 { stepOthers(Float(SeabedShoal.tick)) }
        } else {
            while clock < time { clock += SeabedShoal.tick; stepOthers(Float(SeabedShoal.tick)) }
        }
        if shown != time {
            var out: [SIMD4<Float>] = []
            runs = []
            writeOthers(into: &out, back: Float(min(max((clock - time) / SeabedShoal.tick, 0), 2)), time: time)
            places = out
            shown = time
        }
        return (places, runs)
    }
}
