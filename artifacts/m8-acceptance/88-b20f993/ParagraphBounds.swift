import AppKit

@main @MainActor
struct ParagraphBounds {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        for count in [32, 512, 8192, 32768] {
            for word in ["North trail ", "North trail\n"] {
                let input = String(repeating: word, count: count)
                let storage = NSTextStorage(string: input, attributes: [.font: NSFont.systemFont(ofSize: 14)])
                let content = NSTextContentStorage()
                let manager = NSTextLayoutManager()
                let container = NSTextContainer(size: CGSize(width: 700, height: 10_000_000))
                content.textStorage = storage
                content.addTextLayoutManager(manager)
                manager.textContainer = container
                var visited = 0
                var height: CGFloat = 0
                var last: NSTextLayoutFragment?
                let start = CFAbsoluteTimeGetCurrent()
                manager.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
                    visited += 1
                    last = fragment
                    height = max(height, fragment.layoutFragmentFrame.maxY)
                    return height < 168
                }
                let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
                let end = last.map { content.offset(from: content.documentRange.location, to: $0.rangeInElement.endLocation) } ?? 0
                print(word.hasSuffix("\n") ? "short-paragraphs" : "single-paragraph", input.utf16.count, "fragments", visited, "computed_y", height, "lines_in_last", last?.textLineFragments.count ?? 0, "range_end", end, String(format: "measure_ms %.3f", elapsed))
                precondition(visited > 0)
            }
        }
    }
}
