import Foundation

/// What the mascot does when nothing happens: a short quiet act, then a long
/// rest. Between the acts nothing is animated, so it costs nothing.
enum MascotIdle {
    /// The first act comes soon after the window is opened, the next ones rarely.
    static let firstRest: ClosedRange<Double> = 2.5...4
    static let rest: ClosedRange<Double> = 6...12

    /// Acts and their weights. Blinks prevail; the bigger the move, the rarer it is.
    static func acts(_ mood: MoodPalette) -> [(kind: MascotEvent.Kind, weight: Int)] {
        switch mood {
        // Connected: calm and curious.
        case .split, .proxy, .vpn: [(.blink, 4), (.doubleBlink, 2), (.glance(1), 2), (.glance(-1), 2), (.breath, 3), (.hop, 1)]
        // Paused: sleepy.
        case .paused: [(.doze, 3), (.breath, 2)]
        // No connection: looks around for it.
        case .error: [(.blink, 2), (.glance(1), 2), (.glance(-1), 2)]
        // Off: asleep, only breathes and hardly opens the eye.
        case .neutral: [(.breath, 2), (.doze, 2)]
        }
    }

    /// The next act; never the same one twice in a row.
    static func next(_ mood: MoodPalette, after last: MascotEvent.Kind?, using rng: inout some RandomNumberGenerator) -> MascotEvent.Kind {
        let acts = acts(mood).filter { $0.kind != last }
        var n = Int.random(in: 0..<acts.reduce(0) { $0 + $1.weight }, using: &rng)
        for act in acts {
            if n < act.weight { return act.kind }
            n -= act.weight
        }
        return .blink
    }

    /// Sandbox: `--mascot-idle <name>` repeats one act, to look at it.
    static func named(_ name: String) -> MascotEvent.Kind? {
        ["blink": .blink, "double-blink": .doubleBlink, "glance": .glance(1), "breath": .breath, "hop": .hop, "doze": .doze][name]
    }
}
