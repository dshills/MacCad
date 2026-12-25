import Foundation
import MacCadCore

@MainActor
struct WorkshopLibrary {
    private let defaults: UserDefaults
    private let key = "MacCad.workshopPresets.v1"
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func profiles() throws -> [WorkshopProfile] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return try JSONDecoder().decode([WorkshopProfile].self, from: data)
    }

    func named(_ name: String) throws -> WorkshopProfile {
        guard let profile = try profiles().first(where: { $0.name.lowercased() == name.lowercased() }) else {
            throw MCPFailure("Choose a saved workshop profile.")
        }
        return profile
    }

    func save(_ profile: WorkshopProfile, overwrite: Bool) throws {
        try profile.validate()
        var list = try profiles()
        if let index = list.firstIndex(where: { $0.name.lowercased() == profile.name.lowercased() }) {
            guard overwrite else { throw MCPFailure("A workshop with this name exists. Confirm replacement or choose another name.") }
            list[index] = profile
        } else { list.append(profile) }
        let data = try JSONEncoder().encode(list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        guard list.count <= 32, data.count <= 512 * 1024 else {
            throw MCPFailure("Keep at most 32 workshops, with 512 KB of inventory in total.")
        }
        defaults.set(data, forKey: key)
    }

    func remove(_ name: String) throws {
        let profile = try named(name)
        let kept = try profiles().filter { $0.name != profile.name }
        defaults.set(try JSONEncoder().encode(kept), forKey: key)
    }
}

extension MacCadMCP {
    static let workshopTools: [Tool] = {
        let names = array(string, max: 128, unique: true)
        let box = array(range(0.001...1_000_000), min: 3, max: 3)
        let tolerance = range(0.000001...1000)
        let counts = ["code": string, "quantity": intRange(0...1_000_000)]
        let supply = modelingObject(counts, requiring: ["code", "quantity"])
        var bars = counts
        bars["sizeMM"] = box
        let stock = modelingObject(bars, requiring: ["code", "quantity", "sizeMM"])
        let profile = modelingObject([
            "name": string, "tools": names, "materials": names, "hardware": array(supply, max: 256),
            "stock": array(stock, max: 256), "printerMM": box, "flowMM3S": range(0.001...1_000_000),
            "toleranceMM": tolerance, "kerfMM": range(0...1000)
        ], requiring: ["name"])
        let brief = modelingObject([
            "title": string, "profile": profile, "requiredTools": names, "printMadeParts": boolean, "envelopeMM": box,
            "maxMassGrams": range(0.000001...1e12), "budgetUSD": range(0...1e12), "toleranceMM": tolerance
        ], requiring: ["title"])
        return [
            tool("workshop", "Manage persistent presets on this Mac only. List names, get or delete by name, save a profile (overwrite:true to replace). Inventory matches procurement codes. Stock sizeMM is bar length then section dimensions, printerMM is usable XYZ. Omitted hardware, stock or materials lists disable those checks. Empty lists mean none on hand.",
                 ["action": choice(["list", "get", "save", "delete"]), "name": string, "profile": profile, "overwrite": boolean],
                 requiring: ["action"]),
            tool("set_design_brief", "Replace a document’s workshop requirements or clear them as one Undo step. For replace supply brief. Optional profileName embeds a local preset including its inventory instead of brief.profile. Save the document to persist. Separate from set_requirements. Read with design_brief workshop:true.",
                 ["action": choice(["replace", "clear"]), "revision": integer, "brief": brief, "profileName": string],
                 requiring: ["action", "revision"]),
            tool("check_buildability", "Screen all active bodies including hidden ones against the saved workshop brief or a proposed brief without committing. Optional profileName substitutes a local preset. Inspect a ready plan or a study row. Costs require procurement prices and mass requires densities. Printer fit tests individual made and unassigned bounds at right angles. Print hours are solid volume at flowMM3S. Review means missing data or unresolved layout. Separate from stress and fit verification.",
                 ["revision": integer, "brief": brief, "profileName": string, "planId": string, "studyID": string,
                  "index": integer, "cornerIndex": integer], requiring: ["revision"], readOnly: true)
        ]
    }()

    func workshopRequest(_ name: String, _ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let library = WorkshopLibrary()
        if name == "maccad_workshop" {
            let action: String = try args.required("action")
            switch action {
            case "list" where !args.hasAny(["name", "profile", "overwrite"]): break
            case "get" where !args.hasAny(["profile", "overwrite"]):
                return ["profile": try json(library.named(args.required("name")))]
            case "save" where !args.has("name"):
                try library.save(args.required("profile"), overwrite: args.overwrite())
            case "delete" where !args.hasAny(["profile", "overwrite"]):
                try library.remove(args.required("name"))
            default: throw MCPFailure("Use list alone, get or delete with name, or save with profile and optional overwrite.")
            }
            return ["names": try library.profiles().map(\.name)]
        }
        func resolve(_ fallback: WorkshopBrief?) throws -> WorkshopBrief? {
            var brief: WorkshopBrief? = try args.optional("brief") ?? fallback
            if let preset: String = try args.optional("profileName") {
                guard brief != nil, !args.has("brief") || brief?.profile == nil else {
                    throw MCPFailure("Choose a brief and supply either an embedded profile or profileName.")
                }
                brief?.profile = try library.named(preset)
            }
            return brief
        }
        if name == "maccad_set_design_brief" {
            try requireRevision(args, in: doc)
            let action: String = try args.required("action")
            switch action {
            case "clear" where !args.hasAny(["profileName", "brief"]):
                try doc.saveWorkshop(nil)
            case "replace" where args.has("brief"):
                try doc.saveWorkshop(resolve(nil))
            default: throw MCPFailure("Use clear by itself or replace with a complete brief.")
            }
            return ["revision": doc.part.package.manifest.revision, "hasBrief": doc.part.package.manifest.workshop != nil,
                    "buildability": try json(WorkshopReport(part: doc.part))]
        }
        let source = try await inspectionSource(args, in: doc)
        let part = source.part, brief = try resolve(part.package.manifest.workshop)
        let report = try await Self.runDetached { WorkshopReport(part: part, brief: brief) }
        try source.validate()
        var result = source.details
        result["buildability"] = try json(report)
        if let brief { result["workshop"] = try json(brief) }
        return result
    }
}
