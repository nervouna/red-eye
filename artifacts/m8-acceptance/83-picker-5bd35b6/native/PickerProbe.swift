import SwiftUI

@MainActor enum PickerProbe {
    struct Entry {
        let id: UUID
        let kind: ComposerPicker
        let anchor: ComposerPicker
        let draft: SessionHandle
        let binding: Binding<Bool>
    }
    static var latest: Entry?
    static func observe(_ binding: Binding<Bool>, id: UUID, kind: ComposerPicker, anchor: ComposerPicker, draft: SessionHandle) -> Binding<Bool> {
        latest = Entry(id: id, kind: kind, anchor: anchor, draft: draft, binding: binding)
        return binding
    }
}
