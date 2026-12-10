import Arguments
import Foundation

@main
enum EmailCommand: ArgumentCommand {
    static let name = "email"
    static let defaultChild = HelpCommand.self

    static let children: [ArgumentCommandType] = [
        HelpCommand.self,
        PathCommand.self,
        ExampleCommand.self,
        CheckCommand.self,
        ModuleCommand.self,
        AccountsCommand.self,
        ProbeCommand.self,
        MailboxesCommand.self,
        SearchCommand.self,
        IndexCommand.self,
        ClutterCommand.self,
        ReviewCommand.self,
        PlanCommand.self,
        PlansCommand.self,
        ApplyCommand.self,
        UndoCommand.self,
        UnsubscribeCommand.self,
        BouncesCommand.self,
        BenchCommand.self,
        ReadCommand.self,
        DraftCommand.self,
        SendCommand.self,
    ]

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Read, search, draft and send mail over the accounts in .config/mail/*.frame of every root: your home, then the shared roots in ~/.config/roots.frame."),
        ]
    }

    static func main() async {
        await ArgumentProgram.main(
            command: Self.self,
            errorHandler: { error in
                EmailCLI.writeError(error)
                return 1
            }
        )
    }
}

enum HelpCommand: RunnableArgumentCommand {
    static let name = "help"

    static func run(
        _ invocation: ParsedInvocation
    ) async throws {
        print(
            ArgumentHelpRenderer().render(
                command: try EmailCommand.spec()
            )
        )
    }
}
