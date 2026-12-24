import SwiftUI

struct SheetExit {
    var isDone = true
    var action: () -> Void

    var title: String { isDone ? "Done" : "Not now" }
}

extension EnvironmentValues {
    @Entry var sheetExit: SheetExit?
}

private struct SheetExitButton: ViewModifier {
    @Environment(\.sheetExit) private var exit

    func body(content: Content) -> some View {
        content.toolbar {
            if let exit {
                ToolbarItem(placement: exit.isDone ? .confirmationAction : .topBarTrailing) {
                    Button(exit.title, action: exit.action)
                }
            }
        }
    }
}

extension View {
    func sheetExitButton() -> some View {
        modifier(SheetExitButton())
    }
}
