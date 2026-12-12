import Foundation
import Testing
@testable import TrainingCore

@Suite("WorkoutTemplate folders and kinds (MVP2-162)")
struct WorkoutTemplateFolderTests {
    private func template(folder: String? = nil, purpose: WorkoutPurpose = .general, sessionType: SessionType? = nil) -> WorkoutTemplate {
        WorkoutTemplate(
            name: "Sprints", sport: .running, parameters: [],
            blocks: [TemplateBlock(steps: [TemplateStep(kind: .work, goal: .open, target: .none)])],
            purpose: purpose, sessionType: sessionType, folder: folder)
    }

    @Test("the folder round-trips, and is left out of the stored form when there is none")
    func coding() throws {
        let filed = template(folder: "Track")
        #expect(try JSONDecoder().decode(WorkoutTemplate.self, from: JSONEncoder().encode(filed)).folder == "Track")
        let data = try JSONEncoder().encode(template())
        #expect(!String(decoding: data, as: UTF8.self).contains("folder"))
        #expect(try JSONDecoder().decode(WorkoutTemplate.self, from: data).folder == nil)
    }

    @Test("a folder name is trimmed, and a blank one is none")
    func names() throws {
        var filed = template(folder: "  Track \n")
        #expect(filed.folder == "Track")
        filed.folder = "   "
        #expect(filed.folder == nil)
        #expect(template(folder: "").folder == nil)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(template())) as! [String: Any]
        json["folder"] = " "
        #expect(try JSONDecoder().decode(WorkoutTemplate.self, from: JSONSerialization.data(withJSONObject: json)).folder == nil)
    }

    @Test("two templates that differ only in the folder are not equal")
    func equality() {
        let a = template(folder: "A")
        var b = a
        #expect(a == b)
        b.folder = "B"
        #expect(a != b)
    }

    @Test("the kind comes from the purpose first, then the session type, in order from easy to hard")
    func kinds() {
        #expect(template(sessionType: .easy).kind == .easy)
        #expect(template(sessionType: .recovery).kind == .easy)
        #expect(template(sessionType: .long).kind == .long)
        #expect(template(sessionType: .tempo).kind == .tempo)
        #expect(template(sessionType: .interval).kind == .interval)
        #expect(template(sessionType: .hillRepeats).kind == .hills)
        #expect(template(sessionType: .race).kind == .race)
        #expect(template().kind == .other)
        #expect(template(purpose: .lthrTest, sessionType: .tempo).kind == .test)
        #expect(template(purpose: .maxHRTest).kind == .test)
        #expect(WorkoutKind.allCases.sorted() == [.easy, .long, .tempo, .interval, .hills, .test, .race, .other])
    }

    @Test("the built-in templates have no folder, and each has a kind other than Other")
    func builtIns() {
        #expect(BuiltInWorkoutTemplates.all.allSatisfy { $0.folder == nil })
        #expect(BuiltInWorkoutTemplates.all.filter { $0.kind == .other }.map(\.name) == [])
    }
}
