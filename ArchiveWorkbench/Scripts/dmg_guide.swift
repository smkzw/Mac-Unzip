// What the disk image opens to: a picture that is the install and set-up
// guide, in both languages, and a guide with the same steps in more detail.
// The wording lives here, once. The colors are the family's design tokens as
// the app's color sets hold them, so the window and the app cannot drift apart.
//
//   swift Scripts/dmg_guide.swift <folder> --version 2.0 --url <home page> [--notarized]
import AppKit

// ----- Arguments

var arguments = Array(CommandLine.arguments.dropFirst())
guard let folder = arguments.first, !folder.hasPrefix("-") else {
    print("usage: dmg_guide.swift <folder> --version 2.0 --url <home page> [--notarized]")
    exit(2)
}
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}
let version = option("--version") ?? ""
let page = option("--url") ?? ""
// A notarized build opens without a word from the system; the steps about
// getting past Gatekeeper are left out of what it ships.
let notarized = arguments.contains("--notarized")

// ----- The family's colors

/// A design token of the family in its light look, read from the app's asset
/// catalog: Scripts/make_theme.py writes it there from the family's stylesheet.
func token(_ name: String) -> NSColor {
    let catalog = URL(fileURLWithPath: CommandLine.arguments[0])
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/Resources/Assets.xcassets")
    guard let data = try? Data(contentsOf: catalog.appendingPathComponent("\(name).colorset/Contents.json")),
          let contents = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let looks = contents["colors"] as? [[String: Any]],
          let light = looks.first(where: { ($0["appearances"] as? [Any])?.isEmpty ?? true }),
          let parts = (light["color"] as? [String: Any])?["components"] as? [String: String] else {
        FileHandle.standardError.write(Data("dmg_guide: no color set \"\(name)\" under \(catalog.path); run Scripts/make_theme.py.\n".utf8))
        exit(1)
    }
    func channel(_ name: String) -> Double {
        UInt32((parts[name] ?? "").dropFirst(2), radix: 16).map { Double($0) / 255 } ?? 0
    }
    return NSColor(srgbRed: channel("red"), green: channel("green"), blue: channel("blue"), alpha: Double(parts["alpha"] ?? "") ?? 1)
}

let paper = token("paper"), bar = token("paper2"), surface = token("surface")
let line = token("line"), ink = token("ink"), ink2 = token("ink2"), ink3 = token("ink3")
let accent = token("accent"), accentSoft = token("accentSoft"), accentLine = token("accentLine")
let fillTop = token("accentFillTop"), fillBottom = token("accentFillBottom"), onFill = token("inkOnAccent")
let wash = token("wash")

// ----- What it says

struct Step {
    let title: (zh: String, en: String)
    /// A line or two for the window; nil where the icons say it.
    let brief: (zh: String, en: String)?
    /// The same for the guide, in full.
    let full: (zh: String, en: String)
}

let steps: [Step] = [
    Step(
        title: ("把「Mac 解霸」拖进「应用程序」", "Drag Mac 解霸 into Applications"),
        brief: nil,
        full: (
            "把「Mac 解霸」拖到旁边的「应用程序」文件夹里。以后从「应用程序」打开它，不要直接在安装盘里运行。",
            "Drag Mac 解霸 into the Applications folder beside it. From then on, open it from Applications; do not run it from the installer window."
        )
    ),
] + (notarized ? [Step]() : [
    Step(
        title: ("首次打开", "First launch"),
        brief: (
            "从「应用程序」里打开。被系统拦截时点「完成」，不要点「移到废纸篓」。",
            "Open it from Applications. If macOS blocks it, click Done — not Move to Trash."
        ),
        full: (
            "从「应用程序」里打开 Mac 解霸。这个版本没有经过 Apple 公证，系统会提示无法验证它：点「完成」，不要点「移到废纸篓」。",
            "Open Mac 解霸 from Applications. This build is not notarized by Apple, so macOS says it cannot verify it: click Done, not Move to Trash."
        )
    ),
    Step(
        title: ("放行", "Open anyway"),
        brief: (
            "回到这个窗口，双击上方的「放行入口」，在「隐私与安全性」里点「仍要打开」。只需做一次。",
            "Back in this window, double-click 放行入口 above, then click Open Anyway under Privacy & Security. Once only."
        ),
        full: (
            "回到这个安装窗口，双击「放行入口」。它会打开「系统设置」的「隐私与安全性」，在「安全性」一栏点「仍要打开」。只需做这一次。",
            "Come back to this installer window and double-click 放行入口 (Open Anyway). It opens System Settings at Privacy & Security; under Security, click Open Anyway. Once only."
        )
    ),
]) + [
    Step(
        title: ("打开后的配置", "After it opens"),
        brief: (
            "在「系统设置 → 通用 → 登录项与扩展」里打开 Finder 扩展和快速预览；想双击压缩包就用它打开，在它的「设置」里选。",
            "In System Settings → General → Login Items & Extensions, turn on the Finder and Quick Look extensions; to make it the default, choose so in its Settings."
        ),
        full: (
            "在「系统设置 → 通用 → 登录项与扩展」里，打开「Mac 解霸」的 Finder 扩展和快速预览，右键菜单和空格预览才会出现。想让双击压缩包就用 Mac 解霸 打开，在它的「设置」里点「全部」。",
            "In System Settings → General → Login Items & Extensions, turn on the Finder extension and Quick Look of Mac 解霸, which add the shortcut menu and the space-bar preview. To open archives with it by double-click, click “All” in its Settings."
        )
    ),
]

let guideName = "安装与配置指引.pdf"

/// Out of the system font, Chinese glyphs come back from a PDF as the
/// Kangxi radicals that look the same, and copying or searching goes wrong.
/// Arial Unicode MS keeps its characters and embeds a small subset, so the
/// guide takes its Chinese from it; the Latin still comes from the system font.
private var forPDF = false
private func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
    let latin = NSFont.systemFont(ofSize: size, weight: weight)
    guard forPDF else { return latin }
    let chinese = NSFontDescriptor(fontAttributes: [.name: "Arial Unicode MS"])
    return NSFont(descriptor: latin.fontDescriptor.addingAttributes([.cascadeList: [chinese]]), size: size) ?? latin
}

func text(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, spacing: CGFloat = 2.5) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.lineSpacing = spacing
    return NSAttributedString(string: string, attributes: [.font: font(size: size, weight: weight), .foregroundColor: color, .paragraphStyle: paragraph])
}

/// A step's heading: its Chinese title, then the English one, smaller and fainter.
func headingText(_ step: Step) -> NSAttributedString {
    let title = NSMutableAttributedString(attributedString: text(step.title.zh, size: 13, weight: .semibold, color: ink, spacing: 0))
    title.append(text("    " + step.title.en, size: 11, color: ink3, spacing: 0))
    return title
}

// ----- Text that is measured by the layout it is drawn from

/// Text laid out once for a width and drawn from that layout. Measured with
/// one call and drawn with another, the two round each line's height to
/// pixels of their own, and at twice the scale the last half line is cut off.
final class Paragraph {
    private let lines: [CTLine]
    private let origins: [CGPoint]
    /// The first line's top is this far above its baseline.
    let ascent: CGFloat

    init(_ text: NSAttributedString, width: CGFloat) {
        let setter = CTFramesetterCreateWithAttributedString(text)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 4000), transform: nil)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)
        lines = CTFrameGetLines(frame) as! [CTLine]
        var starts = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &starts)
        origins = starts
        var up: CGFloat = 0, down: CGFloat = 0, leading: CGFloat = 0
        if let first = lines.first { _ = CTLineGetTypographicBounds(first, &up, &down, &leading) }
        ascent = up
    }

    /// From the top of the first line to the bottom of the last.
    var height: CGFloat {
        guard let first = origins.first, let last = origins.last else { return 0 }
        var up: CGFloat = 0, down: CGFloat = 0, leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(lines[lines.count - 1], &up, &down, &leading)
        return abs(first.y - last.y) + ascent + down
    }

    /// The widest line.
    var width: CGFloat {
        lines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }.max() ?? 0
    }

    /// With its top `top` points below the top of the picture, at `x`.
    func draw(_ picture: CGContext, x: CGFloat, top: CGFloat) {
        draw(picture, x: x, baseline: top + ascent)
    }

    func draw(_ picture: CGContext, x: CGFloat, baseline: CGFloat) {
        guard let first = origins.first else { return }
        picture.saveGState()
        // Upright, in a picture whose y counts downwards.
        picture.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (item, origin) in zip(lines, origins) {
            picture.textPosition = CGPoint(x: x + origin.x, y: baseline + (first.y - origin.y))
            CTLineDraw(item, picture)
        }
        picture.restoreGState()
    }
}

// ----- The picture behind the icons

/// A bitmap drawn from the top down, the way the window is laid out.
final class Canvas {
    let picture: CGContext
    let width: CGFloat, height: CGFloat

    init(width: CGFloat, height: CGFloat, scale: CGFloat) {
        self.width = width
        self.height = height
        picture = CGContext(
            data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        picture.translateBy(x: 0, y: CGFloat(picture.height))
        picture.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: picture, flipped: true)
    }

    func file(_ url: URL) {
        NSGraphicsContext.restoreGraphicsState()
        // Its size in points, so that the picture for a Retina display is told apart by its density.
        let rep = NSBitmapImageRep(cgImage: picture.makeImage()!)
        rep.size = NSSize(width: width, height: height)
        let compressed: [NSBitmapImageRep.PropertyKey: Any] = [.compressionMethod: NSNumber(value: NSBitmapImageRep.TIFFCompression.lzw.rawValue)]
        try! rep.representation(using: .tiff, properties: compressed)!.write(to: url)
    }
}

// Icons are 80 points. The layout in Scripts/dmg_settings.py puts the app at
// (128, 142) and Applications at (330, 142), with the way in to Privacy &
// Security at (512, 142), the guide at (632, 142) and the license folder at
// (640, 410). Everything a person has to read is in the top-left 720 by 520,
// the size the window opens at; the rest only keeps a window that opens
// larger, as a tab in one that already exists, from showing bare margins.
let window = (width: CGFloat(960), height: CGFloat(640))
let opening = (width: CGFloat(720), height: CGFloat(520))

/// The wash of the accent at the top left, as each window of the family has it.
func washOfAccent(in picture: CGContext) {
    picture.saveGState()
    picture.translateBy(x: window.width * 0.12, y: -window.height * 0.08)
    picture.scaleBy(x: 1, y: 420 / 900)
    let colors = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [wash.cgColor, wash.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 0.62])!
    picture.drawRadialGradient(colors, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 450, options: [])
    picture.restoreGState()
}

/// A step's number, on the accent's fill.
func badge(_ number: Int, at centre: CGPoint, in picture: CGContext) {
    let radius: CGFloat = 9
    picture.saveGState()
    picture.addEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
    picture.clip()
    let colors = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [fillTop.cgColor, fillBottom.cgColor] as CFArray, locations: [0, 1])!
    picture.drawLinearGradient(colors, start: CGPoint(x: centre.x, y: centre.y - radius), end: CGPoint(x: centre.x, y: centre.y + radius), options: [])
    picture.restoreGState()
    let digit = Paragraph(text("\(number)", size: 11, weight: .bold, color: onFill, spacing: 0), width: 20)
    let height = CGFloat(CTFontGetCapHeight(NSFont.systemFont(ofSize: 11, weight: .bold) as CTFont))
    digit.draw(picture, x: centre.x - digit.width / 2, baseline: centre.y + height / 2)
}

/// A step as a card on the paper: its number, its heading, and a line or
/// three in each language.
struct Card {
    let number: Int
    let heading: Paragraph
    let zh: Paragraph
    let en: Paragraph
    let x: CGFloat, width: CGFloat

    init(_ step: Step, number: Int, x: CGFloat, width: CGFloat) {
        self.number = number
        self.x = x
        self.width = width
        // 14 of margin on each side, and the number's 28.
        let inner = width - 56
        heading = Paragraph(headingText(step), width: inner)
        zh = Paragraph(text(step.brief?.zh ?? "", size: 11.5, color: ink2), width: inner)
        en = Paragraph(text(step.brief?.en ?? "", size: 10.5, color: ink3, spacing: 2), width: inner)
    }

    var height: CGFloat { 12 + heading.height + 7 + zh.height + 4 + en.height + 13 }

    func draw(top: CGFloat, in picture: CGContext) {
        let rect = NSRect(x: x, y: top, width: width, height: height)
        surface.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
        line.setStroke()
        NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).stroke()
        let body = top + 12 + heading.height + 7
        badge(number, at: CGPoint(x: x + 23, y: top + 12 + heading.ascent - 4.5), in: picture)
        heading.draw(picture, x: x + 42, top: top + 12)
        zh.draw(picture, x: x + 14, top: body)
        en.draw(picture, x: x + 14, top: body + zh.height + 4)
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("dmg_guide: \(message)\n".utf8))
    exit(1)
}

func picture(scale: CGFloat) {
    let canvas = Canvas(width: window.width, height: window.height, scale: scale)
    let picture = canvas.picture
    paper.setFill()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: window.width, height: window.height)).fill()
    washOfAccent(in: picture)

    // The bar across the top, as the header of each app of the family.
    bar.setFill()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: window.width, height: 64)).fill()
    picture.move(to: CGPoint(x: 0, y: 64.5))
    picture.addLine(to: CGPoint(x: window.width, y: 64.5))
    picture.setStrokeColor(line.cgColor)
    picture.setLineWidth(1)
    picture.strokePath()
    let name = Paragraph(text("Mac 解霸 \(version)", size: 17, weight: .semibold, color: ink, spacing: 0), width: 400)
    name.draw(picture, x: 32, top: 21)
    let x = 32 + name.width + 12
    // What the window is, in a pill.
    let label = Paragraph(text("安装与配置指引", size: 11.5, weight: .medium, color: accent, spacing: 0), width: 300)
    let pill = NSRect(x: x, y: 20, width: label.width + 18, height: 22)
    accentSoft.setFill()
    NSBezierPath(roundedRect: pill, xRadius: 11, yRadius: 11).fill()
    accentLine.setStroke()
    NSBezierPath(roundedRect: pill.insetBy(dx: 0.5, dy: 0.5), xRadius: 10.5, yRadius: 10.5).stroke()
    label.draw(picture, x: x + 9, top: 20 + (22 - label.height) / 2)
    let subtitle = Paragraph(text("Install & Set-up", size: 12, color: ink3, spacing: 0), width: 300)
    subtitle.draw(picture, x: pill.maxX + 12, top: 20 + (22 - subtitle.height) / 2)

    // Step 1, above the app and the Applications folder, with the arrow between them.
    let lead = Paragraph(headingText(steps[0]), width: 500)
    badge(1, at: CGPoint(x: 41, y: 82 + lead.ascent - 4.5), in: picture)
    lead.draw(picture, x: 60, top: 82)
    accent.withAlphaComponent(0.85).setStroke()
    let shaft = NSBezierPath()
    shaft.move(to: NSPoint(x: 194, y: 142))
    shaft.line(to: NSPoint(x: 262, y: 142))
    shaft.lineWidth = 4
    shaft.lineCapStyle = .round
    shaft.stroke()
    let head = NSBezierPath()
    head.move(to: NSPoint(x: 254, y: 134))
    head.line(to: NSPoint(x: 266, y: 142))
    head.line(to: NSPoint(x: 254, y: 150))
    head.lineWidth = 4
    head.lineCapStyle = .round
    head.lineJoinStyle = .round
    head.stroke()
    // What is dragged from what is only read: a line between them.
    picture.move(to: CGPoint(x: 436, y: 112))
    picture.addLine(to: CGPoint(x: 436, y: 172))
    picture.setStrokeColor(line.cgColor)
    picture.strokePath()

    // The other steps, each a card. The last row leaves room for the license folder.
    let side: CGFloat = 32, gap: CGFloat = 12, span = opening.width - side * 2
    let rows: [[CGFloat]] = notarized ? [[span]] : [[(span - gap) / 2, (span - gap) / 2], [span - 128]]
    var top: CGFloat = 214
    var index = 1
    for widths in rows {
        var cards: [Card] = []
        var x = side
        for width in widths {
            cards.append(Card(steps[index], number: index + 1, x: x, width: width))
            x += width + gap
            index += 1
        }
        for card in cards { card.draw(top: top, in: picture) }
        top += (cards.map(\.height).max() ?? 0) + gap
    }
    if top - gap > opening.height - 24 { fail("the cards reach \(Int(top - gap)) points down; the window is \(Int(opening.height)) and Finder draws the icon labels under the first row.") }

    canvas.file(URL(fileURLWithPath: folder).appendingPathComponent(scale == 1 ? "background.tiff" : "background@2x.tiff"))
}

picture(scale: 1)
picture(scale: 2)

// ----- The guide, with the steps in full

func guide() {
    forPDF = true
    let pageWidth: CGFloat = 560, margin: CGFloat = 52, width = pageWidth - margin * 2
    var blocks: [(NSAttributedString, CGFloat)] = []
    func add(_ paragraph: NSAttributedString, _ width: CGFloat = width) { blocks.append((paragraph, width)) }
    func gap(_ points: CGFloat) { blocks.append((NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: points)]), width)) }

    add(text("Mac 解霸 \(version)", size: 26, weight: .bold, color: ink))
    add(text("安装与配置指引 · Install & Set-up Guide", size: 14, weight: .medium, color: ink3))
    gap(22)
    add(text("Mac 解霸可以打开、浏览、解压和创建 ZIP、7Z、RAR、TAR 等几十种格式的压缩包，需要在 Apple 芯片、macOS 26 或更新的系统上运行。",
             size: 12, color: ink2))
    add(text("Mac 解霸 opens, browses, extracts and creates archives in dozens of formats. It needs an Apple silicon Mac on macOS 26 or later.",
             size: 12, color: ink3))
    for (index, step) in steps.enumerated() {
        gap(18)
        add(text("\(index + 1). \(step.title.zh)", size: 15, weight: .semibold, color: accent))
        add(text(step.title.en, size: 13, weight: .semibold, color: ink3))
        gap(4)
        add(text(step.full.zh, size: 12.5, color: ink2))
        add(text(step.full.en, size: 12, color: ink3))
    }
    if !notarized {
        gap(16)
        add(text("关于“无法验证”的提示", size: 12.5, weight: .semibold, color: ink))
        add(text("这个版本没有经过 Apple 公证，所以第一次打开时系统会拦一下。按第 3 步点「仍要打开」之后，就不会再提示。",
                 size: 12, color: ink2))
        add(text("This build is not notarized by Apple, which is why macOS stops it the first time. After “Open Anyway”, as in step 3, it opens like any other app.",
                 size: 12, color: ink3))
        gap(10)
        add(text("核对过下载文件的 SHA-256 之后，也可以在「终端」里运行下面这一行，去掉隔离标记，打开时就不会有提示：",
                 size: 12, color: ink2))
        add(text("Once the SHA-256 of the download has been checked, this line in Terminal removes the quarantine mark, and there is no word from the system:",
                 size: 12, color: ink3))
        let command = NSMutableAttributedString(string: "  xattr -dr com.apple.quarantine \"/Applications/MacUnzip.app\"  ", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: ink,
            .backgroundColor: surface,
        ])
        add(command, 460)
    }
    gap(22)
    add(text("校验下载 · Verify the download", size: 12.5, weight: .semibold, color: ink))
    add(text("把 DMG 和 MacUnzip-\(version).dmg.sha256 放在同一个文件夹，在那个文件夹里运行：", size: 12, color: ink2))
    add(text("Put the DMG next to MacUnzip-\(version).dmg.sha256 and run, in that folder:", size: 12, color: ink3))
    let check = NSMutableAttributedString(string: "  shasum -a 256 -c MacUnzip-\(version).dmg.sha256  ", attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular), .foregroundColor: ink,
        .backgroundColor: surface,
    ])
    add(check, 400)
    if !page.isEmpty {
        gap(14)
        add(text("主页与源码 · Home page and source: \(page)", size: 12, color: ink2))
    }

    // Measure first, so the page is exactly as tall as the text.
    var heights: [CGFloat] = []
    do {
        // Measuring needs a graphics context of its own.
        let measure = Canvas(width: pageWidth, height: 10, scale: 1)
        _ = measure
        for paragraph in blocks {
            let box = NSSize(width: paragraph.1, height: .greatestFiniteMagnitude)
            heights.append(ceil(paragraph.0.boundingRect(with: box, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height))
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    let pageHeight = margin * 2 + heights.reduce(0, +)

    let url = URL(fileURLWithPath: folder).appendingPathComponent(guideName)
    var box = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
    let context = CGContext(URL(fileURLWithPath: url.path) as CFURL, mediaBox: &box, [
        kCGPDFContextTitle as String: "Mac 解霸 \(version) · 安装与配置指引 Install & Set-up Guide",
    ] as CFDictionary)!
    context.beginPDFPage(nil)
    // The page is the paper, as the window is.
    context.setFillColor(paper.cgColor)
    context.fill(box)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    var top = margin
    for (paragraph, height) in zip(blocks, heights) {
        paragraph.0.draw(with: NSRect(x: margin, y: pageHeight - top - height, width: paragraph.1, height: height),
                         options: [.usesLineFragmentOrigin, .usesFontLeading])
        top += height
    }
    NSGraphicsContext.restoreGraphicsState()
    context.endPDFPage()
    context.closePDF()
}

guide()

// ----- The way in to Privacy & Security, for a build macOS stops

// A file Finder opens with System Settings, straight to where "Open Anyway"
// is. It opens from a disk image that carries the quarantine mark; a .webloc
// with the same address does not.
let wayIn = "放行入口.inetloc"
if !notarized {
    let location = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    	<key>URL</key>
    	<string>x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Security</string>
    </dict>
    </plist>

    """
    try! location.write(to: URL(fileURLWithPath: folder).appendingPathComponent(wayIn), atomically: true, encoding: .utf8)
}

print("wrote background.tiff, background@2x.tiff, \(guideName)\(notarized ? "" : " and \(wayIn)") to \(folder)")
