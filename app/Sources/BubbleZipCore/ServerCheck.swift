import Foundation

/// Asks the engines about the servers one by one. An engine takes a config whole or not at all:
/// one server with a setting it does not know would keep protection from turning on.
public enum ServerCheck {
    /// nil when the engine takes the config, otherwise what it said.
    /// Throws when it could not be asked: nothing is known about the servers then.
    public typealias Ask = (Data) throws -> String?

    /// Ids of the servers an engine refuses, each with the reason.
    public static func refused(_ outbounds: [String: JSONValue], singBox: Ask, xray: Ask) throws -> [String: String] {
        let all = outbounds.sorted { $0.key < $1.key }.map { ($0.key, XrayBridge.opened($0.value)) }
        var out: [String: String] = [:]
        try sift(all.filter { !XrayBridge.carries($0.1) }, into: &out, named: #"outbounds?\[(\d+)\]"#) { part in
            let list = part.map { id, ob -> JSONValue in
                var o = ob.objectValue ?? [:]
                o["tag"] = .string(id)
                return .object(o)
            }
            return try singBox(try JSONValue.object(["outbounds": .array(list)]).encoded(pretty: false))
        }
        try sift(all.filter { XrayBridge.carries($0.1) }, into: &out, named: nil) { part in
            try xray(try XrayBridge.config(servers: part, ports: .test).encoded(pretty: false))
        }
        return out
    }

    /// Takes the refused ones out: by the number in the answer, or by halves when there is none.
    private static func sift(_ servers: [(String, JSONValue)], into out: inout [String: String], named: String?,
                             ask: ([(String, JSONValue)]) throws -> String?) throws {
        var left = servers
        while !left.isEmpty, let answer = try ask(left) {
            if let named, let r = answer.range(of: named, options: .regularExpression),
               let i = Int(answer[r].filter(\.isNumber)), left.indices.contains(i) {
                out[left.remove(at: i).0] = reason(answer)
            } else if left.count == 1 {
                out[left[0].0] = reason(answer)
                return
            } else {
                let half = left.count / 2
                try sift(Array(left[..<half]), into: &out, named: named, ask: ask)
                try sift(Array(left[half...]), into: &out, named: named, ask: ask)
                return
            }
        }
    }

    /// The end of the engine's answer says what is wrong. It must not show a key.
    private static func reason(_ answer: String) -> String {
        let last = answer.split(whereSeparator: \.isNewline).last.map(String.init) ?? answer
        let end = last.components(separatedBy: ": ").suffix(2).joined(separator: ": ")
        return L("The settings of this server do not fit: \(String(Redactor().redact(end).prefix(120)))")
    }
}
