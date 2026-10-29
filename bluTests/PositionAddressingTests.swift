import CoreGraphics
import Foundation
import Testing
@testable import blu

/// Addressing a blob by where it is on screen (D30).
@Suite("Position addressing")
struct PositionAddressingTests {
    // A 2×2 grid plus one in the middle; y grows downwards.
    let topLeft = Project(name: "LEDFIT", color: .blue)
    let topRight = Project(name: "Портфолио", color: .red)
    let bottomLeft = Project(name: "Бот", color: .green)
    let bottomRight = Project(name: "Блог", color: .blue)
    let middle = Project(name: "Лендинг", color: .purple)
    let router = ProjectRouter()

    var projects: [Project] { [topLeft, topRight, bottomLeft, bottomRight, middle] }
    var positions: [UUID: CGPoint] {
        [topLeft.id: CGPoint(x: 100, y: 100), topRight.id: CGPoint(x: 900, y: 100),
         bottomLeft.id: CGPoint(x: 100, y: 700), bottomRight.id: CGPoint(x: 900, y: 700),
         middle.id: CGPoint(x: 500, y: 400)]
    }

    private func route(_ text: String, context: AddressContext? = nil) -> RouteResult {
        router.route(text, projects: projects, context: context, positions: positions)
    }

    @Test(arguments: [
        "Левый верхний, сделай меню", "верхний левый, сделай меню", "Тот, что слева сверху, сделай меню",
        "самый левый верхний: сделай меню", "top left, сделай меню", "левое верхнее пятно, сделай меню",
    ])
    func cornerByTwoDirections(_ text: String) {
        #expect(route(text) == .routed(projectId: topLeft.id, command: "сделай меню", via: .position))
    }

    @Test func otherCorners() {
        #expect(route("Правый нижний, что у тебя?") == .routed(projectId: bottomRight.id, command: "что у тебя?", via: .position))
        #expect(route("нижний левый — покажи результат") == .routed(projectId: bottomLeft.id, command: "покажи результат", via: .position))
        #expect(route("тот, что справа сверху, сделай футер") == .routed(projectId: topRight.id, command: "сделай футер", via: .position))
    }

    @Test(arguments: ["Средний, сделай меню", "тот, что посередине, сделай меню", "центральный, сделай меню",
                      "тот, что в центре, сделай меню"])
    func middleBlob(_ text: String) {
        #expect(route(text) == .routed(projectId: middle.id, command: "сделай меню", via: .position))
    }

    @Test func oneDirectionWithATieAsks() {
        // Two blobs share the right edge: say which instead of guessing.
        let result = route("Тот, что справа, сделай меню")
        #expect(result == .ambiguous(candidates: [topRight.id, bottomRight.id], command: "сделай меню",
                                     term: "тот что справа"))
    }

    @Test func colorNarrowsThePosition() {
        // Two blue blobs: the color alone is ambiguous, with the position it's not.
        #expect(route("Синий справа, сделай меню") == .routed(projectId: bottomRight.id, command: "сделай меню", via: .position))
        #expect(route("левый синий, сделай меню") == .routed(projectId: topLeft.id, command: "сделай меню", via: .position))
        #expect(route("Синий, тот что внизу, сделай меню")
                == .routed(projectId: bottomRight.id, command: "сделай меню", via: .position))
        guard case .ambiguous = route("Синий, сделай меню") else { Issue.record("expected the color to be ambiguous"); return }
    }

    @Test func addressOnly() {
        #expect(route("левый верхний") == .routed(projectId: topLeft.id, command: "", via: .position))
    }

    // MARK: Not an address

    @Test(arguments: ["верхнее меню поменяй", "слева добавь кнопку", "правую колонку убери", "нижний колонтитул почини"])
    func positionWordsInsideCommandsAreNotAddresses(_ text: String) {
        let now = fixedDate()
        let ctx = AddressContext(projectId: middle.id, at: now)
        #expect(router.route(text, projects: projects, context: ctx, positions: positions, now: now)
                == .routed(projectId: middle.id, command: text, via: .context))
    }

    @Test func colorThenCommandWithPositionWord() {
        let only = [topLeft, topRight]
        #expect(router.route("Синий, верхнее меню поменяй", projects: only, positions: positions)
                == .routed(projectId: topLeft.id, command: "верхнее меню поменяй", via: .color))
        #expect(router.route("Синий, справа добавь кнопку", projects: only, positions: positions)
                == .routed(projectId: topLeft.id, command: "справа добавь кнопку", via: .color))
    }

    @Test(arguments: ["поправь меню", "правь README", "лев толстой", "центровка сломалась"])
    func lookalikeWordsAreNotPositions(_ text: String) {
        #expect(route(text) == .unaddressed(command: text))
    }

    @Test func nameStillWins() {
        let named = Project(name: "Правый", color: .green)
        #expect(router.route("Правый, сделай меню", projects: projects + [named], positions: positions)
                == .routed(projectId: named.id, command: "сделай меню", via: .name))
    }

    @Test func withoutKnownPositionsItIsUnaddressed() {
        #expect(router.route("Левый верхний, сделай меню", projects: projects)
                == .unaddressed(command: "Левый верхний, сделай меню"))
    }

    // MARK: Scoring

    @Test func nearlyAlignedBlobsAreATie() {
        let a = UUID(), b = UUID()
        let query = PositionQuery(horizontal: .right, vertical: nil)
        #expect(Set(query.best(among: [a: CGPoint(x: 800, y: 0), b: CGPoint(x: 780, y: 500)])) == [a, b])
        #expect(query.best(among: [a: CGPoint(x: 800, y: 0), b: CGPoint(x: 600, y: 500)]) == [a])
    }
}
