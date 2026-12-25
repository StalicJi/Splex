import AppKit

enum TerminalCommand {
    case copy
    case paste
    case selectAll
    case startSearch
    case searchSelection
    case openLink(TerminalContextMenuLink)
    case clearScreen
    case previousPrompt
    case nextPrompt
}

struct TerminalContextMenuLink {
    let open: @MainActor () -> Void
}

struct TerminalContextMenuRequest {
    let hadSelection: Bool
    let link: TerminalContextMenuLink?
}

typealias TerminalContextMenuProvider = @MainActor (TerminalContextMenuRequest) -> NSMenu?
