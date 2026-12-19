import Foundation

/// Which machine owns a `machine_name`.
///
/// A single claim file per name would be written by whichever machine got there first, and two machines
/// claiming before the sync service has delivered either file would each believe they own it. So every
/// machine writes a claim file of its own, `.voxmd/claims/<name>/<machine-id>.json`, which no other machine
/// ever writes. Whoever then sees more than one claim for a name resolves them the same way, the earliest
/// claim wins (the machine ID breaks a tie), so once the files have arrived both machines agree on who owns
/// the name, and the other one is refused on its next write.
struct MachineClaims {
    struct Claim: Codable, Equatable, Sendable {
        var machine: String
        var claimedAt: Date
    }

    private struct Found {
        var claim: Claim
        /// Relative to the notes folder, for the error message.
        var path: String
    }

    let root: URL
    let name: String

    private var directoryPath: String { ".voxmd/claims/\(name)" }
    /// Where the first version stored its single claim per name. Still honoured, and it wins over new claims.
    private var legacyPath: String { ".voxmd/machine-names/\(name)" }

    /// Records that `machine` owns the name, or throws if another machine does.
    func ensureOwned(by machine: String, at now: Date) throws {
        let found = claims()
        if found.contains(where: { $0.claim.machine == machine }) {
            if let winner = Self.earliest(found), winner.claim.machine != machine {
                throw StoreError.machineNameTaken(name: name, claimFile: winner.path)
            }
            return
        }
        if let winner = Self.earliest(found) {
            throw StoreError.machineNameTaken(name: name, claimFile: winner.path)
        }

        let directory = root.appendingPathComponent(directoryPath, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(Claim(machine: machine, claimedAt: now))
        try data.write(to: directory.appendingPathComponent("\(machine).json"), options: .atomic)
    }

    private static func earliest(_ found: [Found]) -> Found? {
        found.min { ($0.claim.claimedAt, $0.claim.machine) < ($1.claim.claimedAt, $1.claim.machine) }
    }

    private func claims() -> [Found] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let directory = root.appendingPathComponent(directoryPath, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []

        // A file the sync service has only partly delivered does not decode, and counts once it is complete.
        var found: [Found] = names.sorted().filter { $0.hasSuffix(".json") }.compactMap { file in
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(file)),
                  let claim = try? decoder.decode(Claim.self, from: data) else { return nil }
            return Found(claim: claim, path: "\(directoryPath)/\(file)")
        }

        let legacy = root.appendingPathComponent(legacyPath)
        if let owner = try? String(contentsOf: legacy, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !owner.isEmpty {
            found.append(Found(claim: Claim(machine: owner, claimedAt: .distantPast), path: legacyPath))
        }
        return found
    }
}
