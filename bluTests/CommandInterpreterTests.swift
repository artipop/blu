import Testing
@testable import blu

@Suite("CommandInterpreter")
struct CommandInterpreterTests {
    @Test(arguments: ["замолчи", "Стоп", "стоп!", "стой", "помолчи"])
    func silenceOnlyStopsSpeaking(_ text: String) {
        #expect(CommandInterpreter.interpret(text) == .stopSpeaking)
    }

    @Test(arguments: ["останови задачу", "Отмени задачу.", "отмена", "cancel task"])
    func explicitCancel(_ text: String) {
        #expect(CommandInterpreter.interpret(text) == .cancelTask)
    }

    @Test func refineWithNo() {
        #expect(CommandInterpreter.interpret("нет, поменяй боковую панель") == .refine("поменяй боковую панель"))
    }

    @Test func refineWithWaitIMeant() {
        #expect(CommandInterpreter.interpret("стой, я имел в виду боковую панель") == .refine("боковую панель"))
        #expect(CommandInterpreter.interpret("Я имела в виду: боковую панель") == .refine("боковую панель"))
    }

    @Test func wordStartingWithRefinePrefixIsNotRefine() {
        #expect(CommandInterpreter.interpret("нету меню, добавь") == .instruct("нету меню, добавь"))
    }

    @Test func showResult() {
        #expect(CommandInterpreter.interpret("покажи результат") == .showResult)
        #expect(CommandInterpreter.interpret("Покажи результат!") == .showResult)
    }

    @Test func status() {
        #expect(CommandInterpreter.interpret("что у тебя с тестами?") == .status)
        #expect(CommandInterpreter.interpret("Статус") == .status)
    }

    @Test func collapse() {
        #expect(CommandInterpreter.interpret("сверни") == .collapse)
    }

    @Test func plainInstruction() {
        #expect(CommandInterpreter.interpret("  исправь меню  ") == .instruct("исправь меню"))
    }

    @Test(arguments: ["", "   ", "!", "…"])
    func emptyIsAttention(_ text: String) {
        #expect(CommandInterpreter.interpret(text) == .attention)
    }
}
