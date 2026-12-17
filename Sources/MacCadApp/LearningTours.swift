import Foundation
import Combine

@MainActor
final class LearningTours: ObservableObject {
    static let shared = LearningTours(defaults: LearningCenter.preferences)
    private let defaults: UserDefaults

    struct Session {
        let tour: LearningTour
        let steps: [LearningTourStep]
        var index: Int
        var paused = false
        var hidden = false
        var returnIndex: Int?
        var step: LearningTourStep { steps[index] }
        var isLast: Bool { index == steps.count - 1 }
    }

    enum Content {
        case tour(Session)
        case exercise(id: Int, title: String, instruction: String)
    }

    private struct Entry {
        weak var document: SceneDocument?
        let content: Content
    }

    @Published private var entries: [ObjectIdentifier: Entry] = [:]

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ tour: LearningTour) -> String { "MacCad.learning.step.\(tour.rawValue)" }

    func savedStep(for tour: LearningTour) -> Int? {
        guard let index = defaults.object(forKey: key(tour)) as? Int,
              tour.steps.indices.contains(index) else { return nil }
        return index
    }

    func content(in document: SceneDocument) -> Content? {
        guard let entry = entries[ObjectIdentifier(document)], entry.document === document else { return nil }
        return entry.content
    }

    func isActive(in document: SceneDocument) -> Bool {
        guard let content = content(in: document) else { return false }
        if case .tour(let session) = content { return !session.paused }
        return true
    }

    func canResume(_ tour: LearningTour, in document: SceneDocument) -> Bool {
        sessionTour(in: document) == tour
    }

    func sessionTour(in document: SceneDocument) -> LearningTour? {
        guard case .tour(let session) = content(in: document) else { return nil }
        return session.tour
    }

    func target(in document: SceneDocument) -> String? {
        guard case .tour(let session) = content(in: document), !session.paused else { return nil }
        return session.step.target
    }

    private func save(_ session: Session, in document: SceneDocument) {
        defaults.set(session.index, forKey: key(session.tour))
        entries[ObjectIdentifier(document)] = Entry(document: document, content: .tour(session))
    }

    func start(_ tour: LearningTour, in document: SceneDocument, resume: Bool = false) {
        let index = resume ? savedStep(for: tour) ?? 0 : 0
        save(Session(tour: tour, steps: tour.steps, index: index), in: document)
    }

    func exercise(_ example: LearningExample, in document: SceneDocument) {
        entries[ObjectIdentifier(document)] = Entry(document: document, content: .exercise(
            id: example.id, title: example.title, instruction: example.exercise))
    }

    func remove(in document: SceneDocument) {
        if content(in: document) != nil { entries.removeValue(forKey: ObjectIdentifier(document)) }
    }

    @discardableResult
    func dismiss(in document: SceneDocument) -> Bool {
        switch content(in: document) {
        case .tour(var session):
            guard !session.hidden else { return false }
            session.paused = true
            session.hidden = true
            save(session, in: document)
        case .exercise: remove(in: document)
        case nil: return false
        }
        return true
    }

    func control(_ action: String, in document: SceneDocument, step: Int? = nil) throws {
        if action == "exit" { dismiss(in: document); return }
        guard case .tour(var session) = content(in: document) else {
            throw MCPFailure("Open a guided tour in this window first.")
        }
        switch action {
        case "pause": session.paused = true
        case "resume": session.paused = false; session.hidden = false
        case "restart": session.returnIndex = nil; session.index = 0; session.paused = false; session.hidden = false
        case _ where session.paused: throw MCPFailure("Resume this tour first.")
        case "back":
            if let origin = session.returnIndex {
                session.index = origin
                session.returnIndex = nil
            } else {
                guard session.index > 0 else { throw MCPFailure("Already at the first step.") }
                session.index -= 1
            }
        case "next", "skip":
            if action == "next", session.tour == .firstPart,
               !LearningGuidance.evaluate(session.tour, step: session.index, in: document).complete {
                throw MCPFailure("Complete this step or choose Skip.")
            }
            if session.isLast {
                defaults.removeObject(forKey: key(session.tour))
                remove(in: document)
                return
            }
            session.returnIndex = nil
            session.index += 1
        case "jump":
            guard let step, (1...session.steps.count).contains(step) else {
                throw MCPFailure("Choose a step between 1 and \(session.steps.count).")
            }
            guard step != session.index + 1 else { return }
            session.returnIndex = session.index
            session.index = step - 1
        case "follow":
            let guidance = LearningGuidance.evaluate(session.tour, step: session.index, in: document)
            guard let index = guidance.suggestedStep, session.steps.indices.contains(index), index != session.index else {
                throw MCPFailure("There is no alternative step for the current selection.")
            }
            session.returnIndex = session.index
            session.index = index
        case "perform":
            guard let offer = session.step.offer(in: document) else {
                throw MCPFailure("No tour action is available. Check the current step and finish any open command.")
            }
            try offer.perform()
            return
        default: throw MCPFailure("Unknown tour action.")
        }
        save(session, in: document)
    }

    func status(in document: SceneDocument) -> [String: Any] {
        switch content(in: document) {
        case nil: return ["active": false, "paused": false]
        case .exercise(let id, let title, let instruction):
            let article = LearningHelp.context(document)
            return ["active": true, "paused": false, "exerciseID": id, "title": title,
                    "instruction": instruction, "articleID": article.id, "hint": article.summary]
        case .tour(let session):
            let step = session.step
            var result: [String: Any] = [
                "active": !session.paused, "paused": session.paused, "hidden": session.hidden, "tour": session.tour.rawValue,
                "index": session.index, "step": session.index + 1, "total": session.steps.count,
                "title": step.title, "instruction": step.instruction, "target": step.target
            ]
            if !session.paused { result["actionTitle"] = step.offer(in: document)?.title }
            result["prompt"] = step.prompt
            result["returnStep"] = session.returnIndex.map { $0 + 1 }
            let guidance = LearningGuidance.evaluate(session.tour, step: session.index, in: document)
            result["complete"] = guidance.complete
            result["hint"] = guidance.hint
            result["exploring"] = guidance.exploring
            result["articleID"] = guidance.articleID
            result["suggestedStep"] = guidance.suggestedStep.map { $0 + 1 }
            result["suggestedIndex"] = guidance.suggestedStep
            return result
        }
    }
}
