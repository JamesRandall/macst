import Foundation

/// MacST's Top 25: what to look out in the loft. It's a guide, not a
/// shop: each lights up when your own copy of it is in the library.
struct Classic: Identifiable, Hashable {
    let rank: Int
    let title: String
    let year: Int
    let publisher: String
    let genre: String
    let blurb: String
    let hue: Double
    var id: Int { rank }

    static func matching(title: String) -> Classic? {
        let plain = { (s: String) in s.lowercased().replacingOccurrences(of: #"\((side|disc|disk|tape|part).*"#, with: "", options: .regularExpression).replacingOccurrences(of: "^the ", with: "", options: .regularExpression).filter { $0.isLetter || $0.isNumber || $0 == "+" } }
        let t = plain(title)
        return all.first { plain($0.title) == t }
    }

    static let all: [Classic] = [
        .init(rank: 1, title: "Dungeon Master", year: 1987, publisher: "FTL", genre: "Role-playing", blurb: "It was made for the ST, and sold more than a few of them. Real time, real dread: you hear them before you see them.", hue: 0.07),
        .init(rank: 2, title: "Stunt Car Racer", year: 1989, publisher: "MicroStyle", genre: "Driving", blurb: "Geoff Crammond’s roller-coaster tracks, best with two STs and a null-modem cable.", hue: 0.02),
        .init(rank: 3, title: "Speedball 2", year: 1990, publisher: "Image Works", genre: "Sport", blurb: "Brutal Deluxe. The Bitmap Brothers’ steel arena, where winning’s good and three stretchers are better.", hue: 0.60),
        .init(rank: 4, title: "MIDI Maze", year: 1987, publisher: "Hybrid Arts", genre: "Shoot ’em up", blurb: "Up to sixteen STs in a ring, joined by their MIDI ports, with a smiley face in each. Deathmatch, six years early.", hue: 0.15),
        .init(rank: 5, title: "Carrier Command", year: 1988, publisher: "Rainbird", genre: "Strategy", blurb: "An aircraft carrier, sixty-four islands, and another carrier that wants them just as much.", hue: 0.52),
        .init(rank: 6, title: "Xenon 2: Megablast", year: 1989, publisher: "Image Works", genre: "Shoot ’em up", blurb: "The Bitmap Brothers again, with Bomb the Bass, giant nautiluses, and a shop run by an alien.", hue: 0.80),
        .init(rank: 7, title: "The Secret of Monkey Island", year: 1991, publisher: "Lucasfilm Games", genre: "Adventure", blurb: "Guybrush Threepwood wants to be a pirate. Insult swordfighting, and a rubber chicken with a pulley in the middle.", hue: 0.55),
        .init(rank: 8, title: "Oids", year: 1987, publisher: "FTL", genre: "Shoot ’em up", blurb: "Thrust, gravity and small people to rescue, from the makers of Dungeon Master. With a planet editor.", hue: 0.40),
        .init(rank: 9, title: "Lemmings", year: 1991, publisher: "Psygnosis", genre: "Puzzle", blurb: "A hundred green-haired walkers, eight skills, one exit. DMA Design’s masterpiece.", hue: 0.38),
        .init(rank: 10, title: "Populous", year: 1989, publisher: "Electronic Arts", genre: "God game", blurb: "Raise the land, flood the unbelievers. Bullfrog invents a genre, and two can play by cable.", hue: 0.45),
        .init(rank: 11, title: "Rainbow Islands", year: 1990, publisher: "Ocean", genre: "Platform", blurb: "Graftgold’s flawless conversion: walk on rainbows, then drop them on everybody.", hue: 0.88),
        .init(rank: 12, title: "Another World", year: 1991, publisher: "Delphine", genre: "Adventure", blurb: "Éric Chahi’s polygon masterpiece: a physicist, a particle accelerator, a friend made without a word.", hue: 0.58),
        .init(rank: 13, title: "Kick Off 2", year: 1990, publisher: "Anco", genre: "Football", blurb: "Dino Dini’s ball doesn’t stick to anyone’s feet, and that’s the genius of it.", hue: 0.31),
        .init(rank: 14, title: "Damocles", year: 1990, publisher: "Novagen", genre: "Adventure", blurb: "A comet’s going to hit a planet, and there’s a whole solar system to stop it with. Paul Woakes’s sequel to Mercenary.", hue: 0.65),
        .init(rank: 15, title: "Captive", year: 1990, publisher: "Mindscape", genre: "Role-playing", blurb: "Four droids, a briefcase, and more bases than anyone’s ever finished. Tony Crowther’s answer to Dungeon Master.", hue: 0.11),
        .init(rank: 16, title: "Vroom", year: 1991, publisher: "Lankhor", genre: "Driving", blurb: "The smoothest, fastest road the ST ever drew, by a long way.", hue: 0.98),
        .init(rank: 17, title: "Gods", year: 1991, publisher: "Renegade", genre: "Platform", blurb: "The Bitmap Brothers do ancient Greece, in polished stone, with monsters that take notes.", hue: 0.09),
        .init(rank: 18, title: "Elite", year: 1988, publisher: "Firebird", genre: "Space trading", blurb: "Eight galaxies, a cargo of computers and a police record: the BBC Micro’s finest, filled in.", hue: 0.33),
        .init(rank: 19, title: "Time Bandit", year: 1986, publisher: "MichTron", genre: "Action", blurb: "Dozens of lands, two players on a split screen, and proof in the first year that it could.", hue: 0.13),
        .init(rank: 20, title: "Enchanted Land", year: 1990, publisher: "Thalion", genre: "Platform", blurb: "Demo coders make a game: no borders, smooth scrolling, and everything the manual said couldn’t be done.", hue: 0.78),
        .init(rank: 21, title: "Llamatron", year: 1991, publisher: "Llamasoft", genre: "Shoot ’em up", blurb: "Jeff Minter’s shareware Robotron, with sheep, Mandelbrots and toilet rolls. Pay what it’s worth.", hue: 0.28),
        .init(rank: 22, title: "Super Sprint", year: 1987, publisher: "Electric Dreams", genre: "Driving", blurb: "Tiny cars, golden spanners, and three people round one keyboard.", hue: 0.04),
        .init(rank: 23, title: "Buggy Boy", year: 1988, publisher: "Elite", genre: "Driving", blurb: "Logs, flags and fences, on two wheels where possible. The arcade in all but the triple screen.", hue: 0.10),
        .init(rank: 24, title: "Midwinter", year: 1989, publisher: "Rainbird", genre: "Strategy", blurb: "A frozen island to defend, thirty-two people to win over, and skis. Mike Singleton’s epic.", hue: 0.56),
        .init(rank: 25, title: "The Chaos Engine", year: 1993, publisher: "Renegade", genre: "Run and gun", blurb: "A steam-powered Victorian England gone wrong, and two mercenaries to put it right.", hue: 0.06),
    ]
}
