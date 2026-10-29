import SwiftUI

/// The project's MCP servers inside `ProjectEditor` (D35): list, switch, add, edit, remove.
struct MCPServersSection: View {
    @Binding var servers: [MCPServerDefinition]
    /// Values typed for Keychain-held names, by server id and name. Written when the project is saved.
    @Binding var typedSecrets: [String: [String: String]]
    @State private var editing: EditTarget?

    private enum EditTarget: Identifiable {
        case new
        case existing(String)
        var id: String { if case .existing(let id) = self { id } else { "\u{0}new" } }
    }

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing, spacing: 4) {
                ForEach($servers) { $server in
                    HStack {
                        Toggle("", isOn: $server.isEnabled).labelsHidden().toggleStyle(.checkbox)
                            .help("Отдавать агенту")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(server.name)
                            Text(server.location).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Изменить…") { editing = .existing(server.id) }
                        Button {
                            let id = server.id
                            typedSecrets[id] = nil
                            servers.removeAll { $0.id == id }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Убрать сервер (и его ключи из связки ключей)")
                    }
                }
                Button("Добавить MCP-сервер…") { editing = .new }
            }
        } label: {
            Text("MCP-серверы")
            Text("Инструменты, которые агент получает в задачах этого проекта")
        }
        .sheet(item: $editing) { target in
            switch target {
            case .new:
                MCPServerEditor(server: nil, taken: Set(servers.map(\.id))) { server, secrets in
                    servers.append(server)
                    typedSecrets[server.id] = secrets
                }
            case .existing(let id):
                if let current = servers.first(where: { $0.id == id }) {
                    MCPServerEditor(server: current, taken: Set(servers.map(\.id)).subtracting([id])) { server, secrets in
                        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
                        servers[index] = server
                        typedSecrets[id, default: [:]].merge(secrets) { $1 }
                    }
                }
            }
        }
    }
}

/// One server: a command line or a URL, plus variables (environment or headers), each either plain or in the Keychain.
struct MCPServerEditor: View {
    @Environment(\.dismiss) private var dismiss

    let isNew: Bool
    let taken: Set<String>
    let onDone: (MCPServerDefinition, [String: String]) -> Void

    @State private var name: String
    @State private var identifier: String
    @State private var isRemote: Bool
    @State private var commandLine: String
    @State private var url: String
    @State private var variables: [Variable]
    @State private var isEnabled: Bool

    struct Variable: Identifiable {
        var id = UUID()
        var name = ""
        var value = ""
        var isSecret = false
        /// A Keychain-held value is not read back: empty means "keep what is stored".
        var isStored = false
    }

    init(server: MCPServerDefinition?, taken: Set<String>,
         onDone: @escaping (MCPServerDefinition, [String: String]) -> Void) {
        isNew = server == nil
        self.taken = taken
        self.onDone = onDone
        let server = server ?? MCPServerDefinition(id: "")
        _name = State(initialValue: server.name)
        _identifier = State(initialValue: server.id)
        _isRemote = State(initialValue: server.isRemote)
        _commandLine = State(initialValue: ShellWords.join([server.command] + server.arguments))
        _url = State(initialValue: server.url?.absoluteString ?? "")
        _isEnabled = State(initialValue: server.isEnabled)
        let plain = server.isRemote ? server.headers : server.environment
        var rows = plain.sorted { $0.key < $1.key }.map { Variable(name: $0.key, value: $0.value) }
        rows += server.secrets.map { Variable(name: $0, isSecret: true, isStored: !server.id.isEmpty) }
        _variables = State(initialValue: rows)
    }

    private var resolvedId: String {
        MCPServerDefinition.identifier(from: identifier.isEmpty ? name : identifier)
    }

    private var assembled: (MCPServerDefinition, [String: String])? {
        let parts = ShellWords.split(commandLine)
        let endpoint = URL(string: url.trimmingCharacters(in: .whitespaces))
        guard !resolvedId.isEmpty, !taken.contains(resolvedId) else { return nil }
        if isRemote { guard let endpoint, endpoint.scheme?.hasPrefix("http") == true else { return nil } }
        else if parts.isEmpty { return nil }

        var plain: [String: String] = [:], secrets: [String] = [], typed: [String: String] = [:]
        for row in variables {
            let key = row.name.trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            if row.isSecret {
                secrets.append(key)
                if !row.value.isEmpty { typed[key] = row.value }
            } else {
                plain[key] = row.value
            }
        }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let server = MCPServerDefinition(
            id: resolvedId, name: trimmedName.isEmpty ? resolvedId : trimmedName,
            command: isRemote ? "" : parts[0], arguments: isRemote ? [] : Array(parts.dropFirst()),
            environment: isRemote ? [:] : plain, url: isRemote ? endpoint : nil, headers: isRemote ? plain : [:],
            secrets: secrets, isEnabled: isEnabled)
        return (server, typed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "Новый MCP-сервер" : "MCP-сервер «\(name)»")
                .font(.title3.weight(.semibold))
                .padding([.horizontal, .top], 20)

            Form {
                TextField("Название", text: $name, prompt: Text("Kaiten"))
                TextField("Идентификатор", text: $identifier, prompt: Text(resolvedId.isEmpty ? "kaiten" : resolvedId))
                    .help("Префикс инструментов у агента: mcp__\(resolvedId.isEmpty ? "id" : resolvedId)__…")
                    .disabled(!isNew) // Keychain items are keyed by it
                if taken.contains(resolvedId) {
                    Label("Такой идентификатор уже есть в проекте", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                Picker("Запуск", selection: $isRemote) {
                    Text("Команда").tag(false)
                    Text("URL").tag(true)
                }
                .pickerStyle(.segmented)
                if isRemote {
                    TextField("URL", text: $url, prompt: Text("https://example.com/mcp"))
                } else {
                    TextField("Команда", text: $commandLine, prompt: Text("npx -y @theyahia/kaiten-mcp@1.0.0"))
                        .help("Запускается агентом с окружением вашего shell; аргументы — через пробел, в кавычках можно с пробелами")
                }
                Toggle("Включён", isOn: $isEnabled)

                Section {
                    ForEach($variables) { $row in
                        HStack {
                            TextField("", text: $row.name, prompt: Text(isRemote ? "Authorization" : "API_KEY"))
                                .frame(width: 150)
                            if row.isSecret {
                                SecureField("", text: $row.value,
                                            prompt: Text(row.isStored ? "сохранено — пусто, чтобы не менять" : "значение"))
                            } else {
                                TextField("", text: $row.value, prompt: Text("значение"))
                            }
                            Toggle(isOn: $row.isSecret) { Image(systemName: "key.fill") }
                                .toggleStyle(.button)
                                .help("Хранить значение в связке ключей этого Mac")
                            Button {
                                variables.removeAll { $0.id == row.id }
                            } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                    Button(isRemote ? "Добавить заголовок" : "Добавить переменную") {
                        variables.append(Variable(isSecret: true))
                    }
                } header: {
                    Text(isRemote ? "Заголовки" : "Переменные окружения")
                } footer: {
                    Text("Значения с ключом хранятся в связке ключей и не синхронизируются; остальные — в настройках проекта.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Отмена", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Готово") {
                    if let result = assembled { onDone(result.0, result.1) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(assembled == nil)
            }
            .padding(20)
        }
        .frame(width: 560)
    }
}

/// Shell-like splitting and joining of a command line, for showing and editing only: the agent runs the program
/// directly with the arguments, no shell in between.
nonisolated enum ShellWords {
    static func split(_ text: String) -> [String] {
        var parts: [String] = [], current = "", quote: Character?, hasToken = false
        for char in text {
            if let q = quote {
                if char == q { quote = nil } else { current.append(char) }
            } else if char == "\"" || char == "'" {
                quote = char; hasToken = true
            } else if char.isWhitespace {
                if hasToken { parts.append(current); current = ""; hasToken = false }
            } else {
                current.append(char); hasToken = true
            }
        }
        if hasToken { parts.append(current) }
        return parts
    }

    static func join(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty || parts.count > 1 }.map { part in
            let plain = !part.isEmpty && part.allSatisfy { $0.isLetter || $0.isNumber || "-_./@:+=,".contains($0) }
            return plain ? part : (part.contains("\"") ? "'\(part)'" : "\"\(part)\"")
        }.joined(separator: " ")
    }
}

/// The project's "allow without asking" rules inside `ProjectEditor` (D36). Added from approval cards, removed here.
struct ApprovalRulesSection: View {
    @Binding var rules: ApprovalRules

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing, spacing: 4) {
                Toggle("Разрешать всё", isOn: $rules.allowAll)
                    .help("Агент не спрашивает ни о чём в этом проекте")
                ForEach(rules.mcpServers, id: \.self) { server in
                    row("Всё от MCP \(server)") { rules.mcpServers.removeAll { $0 == server } }
                }
                ForEach(rules.similar, id: \.self) { key in
                    row(ApprovalSubject.describe(similarKey: key)) { rules.similar.removeAll { $0 == key } }
                }
                if rules.mcpServers.isEmpty && rules.similar.isEmpty {
                    Text("Добавляются кнопками «Всегда…» в запросе разрешения")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } label: {
            Text("Разрешения без вопроса")
            Text("Правки файлов разрешаются так только внутри папок проекта")
        }
    }

    private func row(_ text: String, remove: @escaping () -> Void) -> some View {
        HStack {
            Text(text).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button(action: remove) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Снова спрашивать")
        }
    }
}
