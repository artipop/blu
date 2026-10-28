import Foundation
import Testing
@testable import blu

@Suite("ProjectRouter")
struct ProjectRouterTests {
    let ledfit = Project(name: "LEDFIT", color: .blue, aliases: ["ледфит", "лед фит"])
    let portfolio = Project(name: "Портфолио", color: .red, aliases: ["сайт", "мой личный сайт"])
    let bot = Project(name: "Бот", color: .green, aliases: ["телеграм бот"])
    let router = ProjectRouter()

    var projects: [Project] { [ledfit, portfolio, bot] }

    // MARK: Color

    @Test func colorRoutesToProjectAndExtractsCommand() {
        #expect(router.route("Синий, исправь меню", projects: projects)
                == .routed(projectId: ledfit.id, command: "исправь меню", via: .color))
    }

    @Test(arguments: ["синяя", "Синее", "синему", "Синенький", "СИНИЙ", "синего", "blue", "Blue"])
    func russianFormsAndEnglishColorWords(_ word: String) {
        #expect(router.route("\(word), исправь меню", projects: projects)
                == .routed(projectId: ledfit.id, command: "исправь меню", via: .color))
    }

    @Test func yoAndYeAreFolded() {
        #expect(router.route("Зелёный, добавь команду", projects: projects)
                == .routed(projectId: bot.id, command: "добавь команду", via: .color))
        #expect(router.route("зеленый добавь команду", projects: projects)
                == .routed(projectId: bot.id, command: "добавь команду", via: .color))
    }

    @Test func fillerWordsAreSkipped() {
        #expect(router.route("эй, синий, исправь меню", projects: projects)
                == .routed(projectId: ledfit.id, command: "исправь меню", via: .color))
        #expect(router.route("Слушай, LEDFIT, покажи результат", projects: projects)
                == .routed(projectId: ledfit.id, command: "покажи результат", via: .name))
    }

    @Test(arguments: ["синтаксис проверь", "синица прилетела", "красота какая", "синь"])
    func wordsStartingWithColorStemsAreNotColors(_ text: String) {
        #expect(router.route(text, projects: projects) == .unaddressed(command: text))
    }

    @Test func colorWithoutProjectIsUnaddressed() {
        #expect(router.route("Жёлтый, сделай", projects: projects) == .unaddressed(command: "Жёлтый, сделай"))
    }

    @Test func colorLexiconBasics() {
        #expect(ColorLexicon.color(for: "голубой") == .cyan)
        #expect(ColorLexicon.color(for: "Жёлтая") == .yellow)
        #expect(ColorLexicon.color(for: "розовенькая") == .pink)
        #expect(ColorLexicon.color(for: "violet") == .purple)
        #expect(ColorLexicon.color(for: "синтаксис") == nil)
        #expect(ColorLexicon.color(for: "") == nil)
    }

    // MARK: Name and alias

    @Test func exactNameIsCaseInsensitive() {
        #expect(router.route("LEDFIT, сделай кнопку", projects: projects)
                == .routed(projectId: ledfit.id, command: "сделай кнопку", via: .name))
        #expect(router.route("ledfit покажи результат", projects: projects)
                == .routed(projectId: ledfit.id, command: "покажи результат", via: .name))
    }

    @Test func multiWordAlias() {
        #expect(router.route("Лед фит, сделай кнопку", projects: projects)
                == .routed(projectId: ledfit.id, command: "сделай кнопку", via: .alias))
        #expect(router.route("мой личный сайт: обнови фото", projects: projects)
                == .routed(projectId: portfolio.id, command: "обнови фото", via: .alias))
        // The longer alias wins over the shorter name "Бот".
        #expect(router.route("телеграм бот, добавь команду", projects: projects)
                == .routed(projectId: bot.id, command: "добавь команду", via: .alias))
    }

    @Test func nameBeatsColor() {
        // A blue project literally named "Красный" and a red project.
        let named = Project(name: "Красный", color: .blue)
        let red = Project(name: "Сайт", color: .red)
        #expect(router.route("Красный, сделай меню", projects: [red, named])
                == .routed(projectId: named.id, command: "сделай меню", via: .name))
    }

    // MARK: Ambiguity

    @Test func twoProjectsOfSameColorAreAmbiguous() {
        let other = Project(name: "Блог", color: .blue)
        let result = router.route("Синий, сделай меню", projects: [ledfit, other, portfolio])
        guard case .ambiguous(let candidates, let command, let term) = result else {
            Issue.record("expected ambiguous, got \(result)")
            return
        }
        #expect(Set(candidates) == [ledfit.id, other.id])
        #expect(command == "сделай меню")
        #expect(term == "синий")
    }

    @Test func sharedAliasIsAmbiguous() {
        let blog = Project(name: "Блог", color: .yellow, aliases: ["Сайт"])
        let result = router.route("сайт, обнови", projects: [portfolio, blog])
        #expect(result == .ambiguous(candidates: [portfolio.id, blog.id], command: "обнови", term: "сайт"))
    }

    // MARK: Context

    @Test func unaddressedWithoutContext() {
        #expect(router.route("исправь меню", projects: projects) == .unaddressed(command: "исправь меню"))
    }

    @Test func freshContextRoutes() {
        let now = fixedDate()
        let ctx = AddressContext(projectId: ledfit.id, at: now.addingTimeInterval(-30))
        #expect(router.route("исправь меню", projects: projects, context: ctx, now: now)
                == .routed(projectId: ledfit.id, command: "исправь меню", via: .context))
        let edge = AddressContext(projectId: ledfit.id, at: now.addingTimeInterval(-90))
        #expect(router.route("исправь меню", projects: projects, context: edge, now: now)
                == .routed(projectId: ledfit.id, command: "исправь меню", via: .context))
    }

    @Test func explicitAddressBeatsContext() {
        let now = fixedDate()
        let ctx = AddressContext(projectId: ledfit.id, at: now)
        #expect(router.route("Красный, обнови", projects: projects, context: ctx, now: now)
                == .routed(projectId: portfolio.id, command: "обнови", via: .color))
    }

    @Test func expiredContextIsUnaddressed() {
        let now = fixedDate()
        let ctx = AddressContext(projectId: ledfit.id, at: now.addingTimeInterval(-91))
        #expect(router.route("исправь меню", projects: projects, context: ctx, now: now)
                == .unaddressed(command: "исправь меню"))
    }

    @Test func contextIgnoredForDeletedProject() {
        let now = fixedDate()
        let ctx = AddressContext(projectId: UUID(), at: now)
        #expect(router.route("исправь меню", projects: projects, context: ctx, now: now)
                == .unaddressed(command: "исправь меню"))
    }

    // MARK: Command remainder

    @Test func leadingPunctuationIsStripped() {
        #expect(router.route("Синий: — исправь меню", projects: projects)
                == .routed(projectId: ledfit.id, command: "исправь меню", via: .color))
        #expect(router.route("LEDFIT!  сделай, пожалуйста, меню.", projects: projects)
                == .routed(projectId: ledfit.id, command: "сделай, пожалуйста, меню", via: .name))
    }

    @Test(arguments: ["Синий", "синий!", "  Синий  ", "эй, синий"])
    func addressOnlyGivesEmptyCommand(_ text: String) {
        #expect(router.route(text, projects: projects)
                == .routed(projectId: ledfit.id, command: "", via: .color))
    }

    @Test func emptyText() {
        #expect(router.route("   ", projects: projects) == .empty)
    }
}
