import AppKit
import OrchestratorShared

// MARK: - What the Wallpaper tab can ask for

// This process had a menu bar item; its menu is now the list of controls it sends to the Orchestrator app
// (WallpaperWire.State), and choosing one there arrives here as a command.

extension AppDelegate {
    func listenForCommands() {
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(command(_:)), name: Notification.Name(WallpaperWire.commandNote),
                                                            object: flowSuite, suspensionBehavior: .deliverImmediately)
    }

    @objc func command(_ note: Notification) {
        guard let id = note.userInfo?["id"] as? String else { return }
        perform(id, note.userInfo?["value"] as? String ?? "")
    }

    /// Does what one control asks, then tells the app how things stand.
    func perform(_ id: String, _ value: String) {
        notice = nil
        let number = Int(value)
        let on = value == "1"
        /// A number that is one of the choices offered.
        func chosen(_ values: [Int]) -> Int? { number.flatMap { values.contains($0) ? $0 : nil } }
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch id {
        case WallpaperWire.askState:
            break
        case WallpaperWire.pause:
            userPaused = on
            updatePaused()
        case "scene":
            guard let n = number, let sc = Scene(rawValue: n) else { break }
            flowDefaults.set(sc.rawValue, forKey: "scene")
            scene = sc
            setStillDesktopPictures()
        case "fps":
            guard let n = chosen(fpsChoices) else { break }
            framesPerSecond = n
            flowDefaults.set(n, forKey: "fps")
            updatePaused()
        case "particles":
            guard let n = chosen(particleChoices) else { break }
            flowDefaults.set(n, forKey: "particles")
            particleCount = n
        case "gliders":
            guard let n = number else { notice = "The number of creatures is a number from 1 to \(maxCreatures)."; break }
            gliderCount = min(max(n, 1), maxCreatures)
            flowDefaults.set(gliderCount, forKey: "gliders")
            renderer.lenias = [:]                    // the grid's fineness depends on the number: new worlds
        case "leniaType":
            guard let n = number, leniaSpecies.indices.contains(n) else { break }
            setLeniaType(n)
            setStillDesktopPictures()
        case "leniaShuffle":
            leniaShuffle = on
            flowDefaults.set(on, forKey: "leniaShuffle")
        case "leniaSetup":
            guard let n = chosen([1, 2]) else { break }
            leniaSoup = n == 2
            flowDefaults.set(n, forKey: "leniaSetup")
            renderer.lenias = [:]
        case "seabedFilm":
            flowDefaults.set(on, forKey: "seabedFilm")
            lookAtFilms()
        case "seabedNew":
            show(SeabedScene.generate(seed: UInt64.random(in: 1...UInt64(UInt32.max))), named: nil)
        case "seabedSave":
            guard !name.isEmpty else { notice = "Give the scene a name to save it."; break }
            do { try SeabedLibrary.save(seabedScene, as: name); show(seabedScene, named: name) }
            catch { notice = "The scene could not be saved: \(error.localizedDescription)" }
        case "seabedLoad":
            guard let s = SeabedLibrary.load(value) else { notice = "The scene “\(value)” could not be read."; break }
            show(s, named: value)
        case "seabedDelete":
            SeabedLibrary.delete(value)
        case "seabedRelief":
            guard let n = chosen(reliefChoices.map(\.0)) else { break }
            seabedRelief = Float(n) / 100
            flowDefaults.set(n, forKey: "seabedRelief")
            var s = seabedScene
            s.relief = seabedRelief
            s.corals = s.scatterCorals(amount: seabedCorals)      // the rocks rise and sink with the floor: stand the corals on them again
            s.plants = s.scatterPlants(amount: seabedPlants)
            show(s, named: nil)                      // the same place with taller or lower hills: no longer the saved scene
        case "seabedRocks":
            guard let n = chosen(rockChoices.map(\.0)) else { break }
            seabedRocks = Float(n) / 100
            flowDefaults.set(n, forKey: "seabedRocks")
            var s = seabedScene
            s.rocks = SeabedScene.scatterRocks(seed: s.seed, amount: seabedRocks)
            s.corals = s.scatterCorals(amount: seabedCorals)      // they grow on the rocks
            s.plants = s.scatterPlants(amount: seabedPlants)      // and the plants on and around both
            show(s, named: nil)                      // the same place with more or fewer rocks
        case "seabedCorals":
            guard let n = chosen(coralChoices.map(\.0)) else { break }
            seabedCorals = Float(n) / 100
            flowDefaults.set(n, forKey: "seabedCorals")
            var s = seabedScene
            s.corals = s.scatterCorals(amount: seabedCorals)
            s.plants = s.scatterPlants(amount: seabedPlants)      // which keep clear of the corals
            show(s, named: nil)                      // the same place with more or fewer corals
        case "seabedPlants":
            guard let n = chosen(plantChoices.map(\.0)) else { break }
            seabedPlants = Float(n) / 100
            flowDefaults.set(n, forKey: "seabedPlants")
            var s = seabedScene
            s.plants = s.scatterPlants(amount: seabedPlants)
            show(s, named: nil)                      // the same place with more or less growing in it
        case "seabedFish":
            guard let n = chosen(fishChoices.map(\.0)) else { break }
            seabedFish = n
            flowDefaults.set(n, forKey: "seabedFish")
        case "seabedFishing":
            seabedFishing = on
            flowDefaults.set(on, forKey: "seabedFishing")
        case "seabedHour":
            guard let n = chosen(hourChoices.map(\.0)) else { break }
            seabedHour = n
            flowDefaults.set(n, forKey: "seabedHour")
            setStillDesktopPictures()
        case "seabedWeather":
            guard let n = chosen(weatherChoices.map(\.0)) else { break }
            seabedWeather = n
            flowDefaults.set(n, forKey: "seabedWeather")
            if n == -1 { LiveWeather.fetch() }
        case "weatherPlace":
            guard !name.isEmpty else { break }
            LiveWeather.setPlace(name) { [weak self] found in
                if !found { self?.notice = "No place called “\(name)” was found." }
                self?.publish()
            }
        case "seabedGrowth":
            guard let n = chosen(growthChoices.map(\.0)) else { break }
            seabedGrowth = Float(n) / 100
            flowDefaults.set(n, forKey: "seabedGrowth")
            seabedRockData = seabedScene.rockInstances
            setStillDesktopPictures()
        default:
            break
        }
        publish()
    }

    /// The name the scene on screen was saved or loaded under, while it is still that scene.
    var seabedName: String? {
        get {
            guard let n = flowDefaults.string(forKey: "seabedSceneName"), SeabedLibrary.load(n) == seabedScene else { return nil }
            return n
        }
        set { flowDefaults.set(newValue, forKey: "seabedSceneName") }
    }

    /// Shows a scene, and remembers it for the next launch.
    func show(_ s: SeabedScene, named name: String?) {
        seabedScene = s
        flowDefaults.set(s.json, forKey: "seabedScene")
        seabedName = name
        setStillDesktopPictures()
    }

    func setLeniaType(_ n: Int) {
        leniaType = n
        flowDefaults.set(n + 1, forKey: "leniaType")
        renderer.lenias = [:]                    // each kind has its own grid: new worlds
    }

    // MARK: The state the tab draws

    /// Writes how things stand to the state file and says so on the channel.
    func publish() {
        let state = snapshot()
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: flowHome, withIntermediateDirectories: true)
        try? data.write(to: flowHome.appendingPathComponent(WallpaperWire.stateFile), options: .atomic)
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(WallpaperWire.stateNote), object: flowSuite, userInfo: nil, deliverImmediately: true)
    }

    /// Every control that applies to the wallpaper on screen, in the order the menu had them.
    func snapshot() -> WallpaperWire.State {
        typealias Control = WallpaperWire.Control
        func choices(_ pairs: [(Int, String)]) -> [WallpaperWire.Choice] { pairs.map { WallpaperWire.Choice(value: "\($0.0)", title: $0.1) } }
        func choice(_ id: String, _ title: String, _ value: Int, _ pairs: [(Int, String)], detail: String? = nil) -> Control {
            Control(id: id, title: title, kind: .choice, value: "\(value)", choices: choices(pairs), detail: detail)
        }
        func toggle(_ id: String, _ title: String, _ on: Bool, detail: String? = nil) -> Control {
            Control(id: id, title: title, kind: .toggle, value: on ? "1" : "0", detail: detail)
        }

        var main = [
            choice("scene", "Wallpaper", scene.rawValue, Scene.allCases.map { ($0.rawValue, $0.title) }),
            choice("fps", "Frame Rate", framesPerSecond, fpsChoices.map { ($0, "\($0) fps") }),
        ]
        if scene.particles { main.append(choice("particles", "Particles", particleCount, particleChoices.map { ($0, "\($0 / 1000)k") })) }
        var sections = [WallpaperWire.Section(id: "wallpaper", title: "Wallpaper", controls: main)]

        if scene == .lenia {
            // the kinds, grouped by genus (the first word of the Latin name) when a genus has several
            var genera: [String: Int] = [:]
            for sp in leniaSpecies { genera[String(sp.latin.split(separator: " ").first ?? ""), default: 0] += 1 }
            let kinds = leniaSpecies.enumerated().map { n, sp -> WallpaperWire.Choice in
                let genus = String(sp.latin.split(separator: " ").first ?? "")
                return WallpaperWire.Choice(value: "\(n)", title: sp.latin, group: (genera[genus] ?? 0) > 1 ? genus : nil)
            }.sorted { ($0.group ?? $0.title, $0.title) < ($1.group ?? $1.title, $1.title) }
            sections.append(WallpaperWire.Section(id: "lenia", title: "Lenia", controls: [
                choice("gliders", "Creatures", gliderCount, gliderChoices.map { ($0, "\($0)") }),
                Control(id: "gliders", title: "Another Number", kind: .text, value: "\(gliderCount)",
                        detail: "On each screen, from 1 to \(maxCreatures). Large numbers make the creatures smaller and cost more GPU time."),
                Control(id: "leniaType", title: "Kind", kind: .choice, value: "\(leniaType)", choices: kinds),
                toggle("leniaShuffle", "Shuffle Every 3 Minutes", leniaShuffle),
                choice("leniaSetup", "Setup", leniaSoup ? 2 : 1, [(1, "Kept Population"), (2, "Soup")]),
            ]))
        }

        if scene == .seabed {
            let name = seabedName
            var controls = [
                toggle("seabedFilm", "Play as a Film (Low Energy)", flowDefaults.object(forKey: "seabedFilm") as? Bool ?? true,
                       detail: "The sea floor is recorded once and played back, which costs far less than drawing it live."),
                Control(id: "seabedNew", title: "New Scene", kind: .action, detail: "A new sea floor, laid out at random."),
                Control(id: "seabedSave", title: "Save Scene As", kind: .text, value: name ?? "", detail: "Name", button: "Save"),
                choice("seabedRelief", "Terrain", Int(((seabedScene.relief ?? 1) * 100).rounded()), reliefChoices),
                choice("seabedRocks", "Rocks", Int((seabedRocks * 100).rounded()), rockChoices),
                choice("seabedCorals", "Corals", Int((seabedCorals * 100).rounded()), coralChoices),
                choice("seabedPlants", "Vegetation", Int((seabedPlants * 100).rounded()), plantChoices),
                choice("seabedFish", "Fish", seabedFish, fishChoices),
                toggle("seabedFishing", "Fishing Lines", seabedFishing),
                choice("seabedHour", "Time of Day", seabedHour, hourChoices),
                choice("seabedWeather", "Weather", seabedWeather, weatherChoices.map { ($0.0, $0.1) }, detail: liveWeatherNote),
                Control(id: "weatherPlace", title: "Weather of", kind: .text, value: LiveWeather.place?.name.split(separator: ",").first.map(String.init) ?? "",
                        detail: "A town's name. It is looked up at open-meteo.com, which also gives the weather."),
                choice("seabedGrowth", "Rock Growth", Int((seabedGrowth * 100).rounded()), growthChoices),
            ]
            let names = SeabedLibrary.names
            if !names.isEmpty {
                controls.append(Control(id: "seabedLoad", title: "Saved Scenes", kind: .library, value: name ?? "",
                                        choices: names.map { WallpaperWire.Choice(value: $0, title: $0) }, deleteID: "seabedDelete"))
            }
            sections.append(WallpaperWire.Section(id: "seabed", title: "Sea Floor", controls: controls))
        }
        return WallpaperWire.State(pid: ProcessInfo.processInfo.processIdentifier, paused: userPaused, notice: notice, sections: sections)
    }
}
