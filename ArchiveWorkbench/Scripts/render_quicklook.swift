// Renders what the Quick Look extension shows for an archive, without the
// system having enabled the extension: the built extension is loaded into this
// process and asked for its page the way Quick Look asks. No window is shown.
//
//   swift Scripts/render_quicklook.swift <MacUnzip.app> <archive> <page.png>
//   swift Scripts/render_quicklook.swift <MacUnzip.app> <archive> <page.png> -- -AppleLanguages "(zh-Hans)"
import AppKit
import QuickLookUI

let arguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }.prefix(3)
guard arguments.count == 3 else {
    print("usage: render_quicklook.swift <MacUnzip.app> <archive> <page.png>")
    exit(2)
}
let app = URL(fileURLWithPath: arguments[0], isDirectory: true)
let plugIns = app.appendingPathComponent("Contents/PlugIns")
let extensions = (try? FileManager.default.contentsOfDirectory(at: plugIns, includingPropertiesForKeys: nil)) ?? []
let quickLook = extensions.first { url in
    let info = (try? PropertyListSerialization.propertyList(
        from: Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")), format: nil)) as? [String: Any]
    return ((info?["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String) == "com.apple.quicklook.preview"
}
guard let appex = quickLook else { print("no Quick Look extension in \(app.path)"); exit(3) }
let executable = appex.appendingPathComponent("Contents/MacOS/MacUnzipQLExtension").path
guard dlopen(executable, RTLD_LOCAL) != nil else { print("could not load \(executable): \(String(cString: dlerror()))"); exit(4) }
guard let type = NSClassFromString("MacUnzipQLExtension.PreviewViewController") as? NSViewController.Type else {
    print("no principal class in the extension"); exit(5)
}
let controller = type.init()
guard let prepare = (controller as? QLPreviewingController)?.preparePreviewOfFile else { print("not a Quick Look controller"); exit(6) }
_ = controller.view
var done = false
let started = Date()
prepare(URL(fileURLWithPath: arguments[1])) { error in
    let view = controller.view
    view.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
    view.layoutSubtreeIfNeeded()
    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arguments[2]))
    }
    func textViews(in view: NSView) -> [NSTextView] {
        (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap { textViews(in: $0) }
    }
    print("prepared in \(String(format: "%.0f", Date().timeIntervalSince(started) * 1000)) ms, error: \(error.map { "\($0)" } ?? "none")")
    print(textViews(in: view).map(\.string).joined(separator: "\n"))
    done = true
}
while !done && Date().timeIntervalSince(started) < 40 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
exit(done ? 0 : 7)
