#!/usr/bin/env swift
// Captures MacUnzip v3.0 standard README screenshots AND the full v3 acceptance matrix.
// Standard shots -> ArchiveWorkbench/Assets/screenshots/
// V3 acceptance shots -> /Users/smkzw/Library/Application Support/orca/chat-scratch/2c647f0e-9c57-48a4-a183-d24ba686255c/v3-screenshots/
//
// Usage: swift ArchiveWorkbench/Scripts/capture_screenshots.swift [MacUnzip.app]

import AppKit
import CoreGraphics
import Foundation
import ImageIO

enum Capture {
    static let arguments = Array(CommandLine.arguments.dropFirst())
    static let script = URL(fileURLWithPath: CommandLine.arguments[0])
    static let standardOut = script.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Assets/screenshots", isDirectory: true)
    static let v3Out = URL(fileURLWithPath: "/Users/smkzw/Library/Application Support/orca/chat-scratch/2c647f0e-9c57-48a4-a183-d24ba686255c/v3-screenshots", isDirectory: true)
    static let app = arguments.first { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: $0) }
        ?? URL(fileURLWithPath: "ArchiveWorkbench/build/dd/Build/Products/Debug/MacUnzip.app")

    static let root = URL(fileURLWithPath: "/private/tmp/MacUnzip 示例", isDirectory: true)
    static let preferences = Bundle(url: app)?.bundleIdentifier ?? "com.smkzw.MacUnzip.debug"
    static let snapshot = root.appendingPathComponent("Preferences.plist")
    static var saved = false

    static let work = root.appendingPathComponent("项目文件", isDirectory: true)
    static let demo = work.appendingPathComponent("示例项目", isDirectory: true)
    static let archive = work.appendingPathComponent("示例项目.zip")

    // User's original single-folder scenario (81 files inside 1 root folder).
    static let singleFolderSrc = work.appendingPathComponent("MG-K10_CRSwNP_项目复盘与III期设计", isDirectory: true)
    static let singleFolderArchive = work.appendingPathComponent("MG-K10_CRSwNP_项目复盘与III期设计_V5.2_20261207.zip")

    static let tabArchive2 = work.appendingPathComponent("临床资料包_2026.zip")
    static let tabArchive3 = work.appendingPathComponent("影像数据集_汇总.zip")

    static var pid: pid_t = 0
    static var previous: pid_t = 0

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data(("capture: " + message + "\n").utf8))
        quit()
        restore()
        try? FileManager.default.removeItem(at: root)
        exit(1)
    }

    static func restore() {
        guard saved else { return }
        sh("/usr/bin/defaults", ["delete", preferences], tolerant: true)
        if FileManager.default.fileExists(atPath: snapshot.path) {
            sh("/usr/bin/defaults", ["import", preferences, snapshot.path])
        }
    }

    static func savePreferences() {
        if !sh("/usr/bin/defaults", ["read", preferences], tolerant: true).isEmpty {
            sh("/usr/bin/defaults", ["export", preferences, snapshot.path])
        }
        saved = true
        sh("/usr/bin/defaults", ["delete", preferences], tolerant: true)
    }

    @discardableResult
    static func sh(_ command: String, _ arguments: [String], input: String? = nil, directory: URL? = nil, tolerant: Bool = false) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let out = Pipe(), err = Pipe()
        if let input {
            let feed = Pipe()
            feed.fileHandleForWriting.write(Data(input.utf8))
            feed.fileHandleForWriting.closeFile()
            process.standardInput = feed
        }
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { fail("\(command) could not start: \(error)") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus != 0, !tolerant {
            fail("\(command) \(arguments.joined(separator: " ")) failed (\(process.terminationStatus)): "
                + String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        return text
    }

    @discardableResult
    static func tell(_ body: String) -> String {
        sh("/usr/bin/osascript", ["-"], input: """
        tell application "System Events"
            tell process "MacUnzip"
        \(body)
            end tell
        end tell
        """, tolerant: true)
    }

    static func waitFor(_ what: String, timeout: TimeInterval = 25, _ body: () -> String?) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let answer = body(), !answer.isEmpty { return answer }
            Thread.sleep(forTimeInterval: 0.25)
        }
        fail("timed out waiting for \(what)")
    }

    static func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    // MARK: Launch

    static func launch(_ arguments: [String], dark: Bool = false, foreground: Bool = false) {
        var launching = [
            "-AppleLanguages", "(zh-Hans)",
            "-recent.archives", "()",
            dark ? "-AppleInterfaceStyle" : "-NSRequiresAquaSystemAppearance", dark ? "Dark" : "YES",
        ]
        launching += arguments
        var openArgs = foreground ? ["-n", app.path, "--args"] : ["-g", "-n", app.path, "--args"]
        openArgs += launching
        sh("/usr/bin/open", openArgs)
        pid = Int32(waitFor("the app to start", timeout: 40) {
            let running = sh("/usr/bin/pgrep", ["-x", "MacUnzip"], tolerant: true).split(separator: "\n")
            return running.first { Int32($0) != previous }.map(String.init)
        }) ?? 0
        _ = waitFor("the window", timeout: 40) {
            if windows().contains(where: { $0.area > 10_000 }) { return "ready" }
            let count = tell("if (count of windows) is 0 then return \"\"\nreturn \"ready\"")
            return count.isEmpty ? nil : count
        }
        pause(1.0)
    }

    static func quit() {
        guard pid != 0, kill(pid, 0) == 0 else { return }
        NSRunningApplication(processIdentifier: pid)?.terminate()
        let deadline = Date().addingTimeInterval(10)
        while kill(pid, 0) == 0, Date() < deadline { pause(0.2) }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        previous = pid
        pid = 0
        pause(0.8)
    }

    // MARK: Window & Capture

    static func sizeWindow(_ width: Int = 1160, _ height: Int = 740) {
        let out = tell("""
        set position of window 1 to {80, 70}
        set size of window 1 to {\(width), \(height)}
        delay 0.3
        set s to size of window 1
        return (item 1 of s as text) & "x" & (item 2 of s as text)
        """)
        print("window size requested=\(width)x\(height) actual=\(out)")
        pause(0.6)
    }

    static func windows() -> [(id: Int, area: Int, bounds: CGRect)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard (window[kCGWindowOwnerPID as String] as? Int) == Int(pid),
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let id = window[kCGWindowNumber as String] as? Int,
                  let dict = window[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            let rect = CGRect(x: dict["X", default: 0], y: dict["Y", default: 0], width: dict["Width", default: 0], height: dict["Height", default: 0])
            return (id, Int(rect.width * rect.height), rect)
        }
    }

    static func shoot(_ name: String, to folder: URL, smallest: Bool = false) {
        let sorted = windows().sorted { $0.area < $1.area }
        guard let target = smallest ? sorted.first : sorted.last else { fail("no window to capture for \(name)") }
        sh("/usr/sbin/screencapture", ["-x", "-l", String(target.id), folder.appendingPathComponent(name).path])
        print("captured \(folder.lastPathComponent)/\(name)")
    }

    static func shootRegion(windowBounds rect: CGRect, name: String, to folder: URL) {
        let pad: CGFloat = 18
        let r = rect.insetBy(dx: -pad, dy: -pad)
        let region = "\(Int(r.origin.x)),\(Int(r.origin.y)),\(Int(r.width)),\(Int(r.height))"
        sh("/usr/sbin/screencapture", ["-x", "-R", region, folder.appendingPathComponent(name).path])
        print("captured region \(folder.lastPathComponent)/\(name)")
    }

    static func shootSheet(_ name: String, to folder: URL) {
        let sorted = windows().sorted { $0.area < $1.area }
        guard let target = sorted.last else { fail("no window to capture for \(name)") }
        let frame = tell("set p to position of sheet 1 of window 1\nset s to size of sheet 1 of window 1\nreturn (item 1 of p as text) & \",\" & (item 2 of p as text) & \",\" & (item 1 of s as text) & \",\" & (item 2 of s as text)")
        let origin = tell("set p to position of window 1\nreturn (item 1 of p as text) & \",\" & (item 2 of p as text)")
        let windowSize = tell("set s to size of window 1\nreturn (item 1 of s as text) & \",\" & (item 2 of s as text)")
        let parts = frame.split(separator: ",").compactMap { Double($0) }
        let corner = origin.split(separator: ",").compactMap { Double($0) }
        let win = windowSize.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4, corner.count == 2, win.count == 2 else { fail("no sheet for \(name): \(frame)") }
        let temporary = root.appendingPathComponent("sheet-window.png")
        sh("/usr/sbin/screencapture", ["-x", "-l", String(target.id), temporary.path])
        cut(
            temporary, of: CGSize(width: win[0], height: win[1]),
            to: NSRect(x: parts[0] - corner[0], y: parts[1] - corner[1], width: parts[2], height: parts[3]),
            as: folder.appendingPathComponent(name)
        )
        print("captured \(folder.lastPathComponent)/\(name)")
    }

    static func cut(_ image: URL, of window: CGSize, to frame: NSRect, as to: URL) {
        guard let source = CGImageSourceCreateWithURL(image as CFURL, nil),
              let whole = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("\(image.lastPathComponent) could not be read") }
        let pixels = (whole.width, whole.height)
        guard let data = whole.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { fail("\(image.lastPathComponent) could not be read") }
        let bpp = whole.bitsPerPixel / 8, bpr = whole.bytesPerRow
        func isNothing(_ x: Int, _ y: Int) -> Bool {
            let at = y * bpr + x * bpp
            return (0..<3).allSatisfy { bytes[at + $0] == 0 }
        }
        var left = 0
        while left < pixels.0, isNothing(left, pixels.1 / 2) { left += 1 }
        var top = 0
        while top < pixels.1, isNothing(pixels.0 / 2, top) { top += 1 }
        let scale = Double(pixels.0 - 2 * left) / window.width
        let rect = CGRect(
            x: (Double(left) + frame.minX * scale).rounded(.down),
            y: (Double(top) + frame.minY * scale).rounded(.down),
            width: (frame.width * scale).rounded(.down),
            height: (frame.height * scale).rounded(.down)
        )
        guard let part = whole.cropping(to: rect) else { fail("\(image.lastPathComponent) could not be cut") }
        let destination = CGImageDestinationCreateWithURL(to as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, part, nil)
        CGImageDestinationFinalize(destination)
    }

    static func pressAX(identifier: String) -> String {
        tell("""
        try
            set els to entire contents of toolbar 1 of window 1
            repeat with e in els
                try
                    if (value of attribute "AXIdentifier" of e) as text is "\(identifier)" then
                        try
                            perform action "AXShowMenu" of e
                            return "menu"
                        end try
                        perform action "AXPress" of e
                        return "press"
                    end if
                end try
            end repeat
        end try
        set els to entire contents of window 1
        repeat with e in els
            try
                if (value of attribute "AXIdentifier" of e) as text is "\(identifier)" then
                    try
                        perform action "AXShowMenu" of e
                        return "menu"
                    end try
                    perform action "AXPress" of e
                    return "press"
                end if
            end try
        end repeat
        return ""
        """)
    }

    // MARK: Fixtures

    static func landscape(_ file: String, sky: (UInt32, UInt32), glow: UInt32, ridges: [UInt32], water: (UInt32, UInt32), seed: Int) {
        let width = 1600, height = 1000
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
        func gradient(_ colors: [CGColor]) -> CGGradient {
            CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 1])!
        }
        context.drawLinearGradient(
            gradient([color(sky.0), color(sky.1)]),
            start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: 0, y: CGFloat(height) * 0.42), options: []
        )
        let sun = CGPoint(x: CGFloat(width) * (0.3 + CGFloat(seed % 3) * 0.2), y: CGFloat(height) * 0.5)
        context.drawRadialGradient(
            CGGradient(colorsSpace: nil, colors: [color(glow, alpha: 0.9), color(glow, alpha: 0)] as CFArray, locations: [0, 1])!,
            startCenter: sun, startRadius: 0, endCenter: sun, endRadius: 420, options: []
        )
        for (level, hex) in ridges.enumerated() {
            let base = CGFloat(height) * (0.5 - CGFloat(level) * 0.055)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 0))
            for x in stride(from: 0, through: width, by: 4) {
                let t = CGFloat(x) / CGFloat(width)
                let rise = sin(t * 6.3 + CGFloat(seed) + CGFloat(level) * 1.7) * 90
                    + sin(t * 17 + CGFloat(level) * 0.9) * 45 + sin(t * 41 + 2) * 14
                path.addLine(to: CGPoint(x: CGFloat(x), y: base + rise * (1 + CGFloat(level)) * 0.5))
            }
            path.addLine(to: CGPoint(x: CGFloat(width), y: 0))
            path.closeSubpath()
            context.addPath(path)
            context.setFillColor(color(hex, alpha: level == 0 ? 0.6 : 1))
            context.fillPath()
        }
        context.drawLinearGradient(
            gradient([color(water.0), color(water.1)]),
            start: CGPoint(x: 0, y: CGFloat(height) * 0.24), end: CGPoint(x: 0, y: 0), options: []
        )
        context.setFillColor(color(0xFFFFFF, alpha: 0.16))
        for line in 0..<26 {
            let y = CGFloat(height) * (0.03 + CGFloat(line) * 0.008)
            context.fill(CGRect(x: sun.x - 170 + CGFloat((line * 11) % 60), y: y, width: 340 - CGFloat((line * 23) % 200), height: 2))
        }
        let destination = CGImageDestinationCreateWithURL(
            demo.appendingPathComponent(file) as CFURL, "public.png" as CFString, 1, nil
        )!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
    }

    static func makeFixtures() {
        try! FileManager.default.createDirectory(at: demo, withIntermediateDirectories: true)
        func write(_ text: String, under base: URL, _ path: [String]) {
            let url = path.reduce(base) { $0.appendingPathComponent($1) }
            try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! text.write(to: url, atomically: true, encoding: .utf8)
        }
        landscape("晨雾.png", sky: (0x6E9AAF, 0xE4EEF0), glow: 0xFFFFFF, ridges: [0xBFD5D8, 0x8FB3B8, 0x5E8892, 0x375E6C], water: (0xA9CBD1, 0x2F5A6B), seed: 1)
        landscape("海湾.png", sky: (0x5FBEEB, 0xEAF7FF), glow: 0xFFFFFF, ridges: [0xB9D8CF, 0x86B2A2, 0x4F8A7C, 0x2C5D57], water: (0x7FD0E8, 0x1B6E96), seed: 4)
        landscape("山径.png", sky: (0x4B2A73, 0xFF8A5C), glow: 0xFFD08A, ridges: [0xE09A8A, 0xA9667A, 0x6C3F66, 0x35244B], water: (0xFFA470, 0x4A2C5E), seed: 7)
        landscape("湖心.png", sky: (0x1F6F8B, 0xBFE8D8), glow: 0xF3FFF4, ridges: [0xA8D8C8, 0x6FB3A4, 0x3D857F, 0x1F5A5B], water: (0x9FE0D0, 0x14505A), seed: 2)
        landscape("沙丘.png", sky: (0xF2B56B, 0xFDF0D5), glow: 0xFFF7E0, ridges: [0xEBC48F, 0xD9A05B, 0xB9773F, 0x8C5230], water: (0xF6D9A8, 0xA9663F), seed: 5)
        landscape("雪岭.png", sky: (0x6D8FB3, 0xF2F6FA), glow: 0xFFFFFF, ridges: [0xD5E2EC, 0xA9BFD3, 0x7A97B5, 0x4A6687], water: (0xDCEAF4, 0x5B7A9C), seed: 9)
        write("# 示例项目\n\n这是一个虚构的项目，只用于演示压缩包的浏览与预览。\n", under: demo, ["文稿", "README.md"])
        write("三月第一周：确定配色与版式。\n三月第二周：完成插画的第一稿。\n", under: demo, ["文稿", "进度.txt"])
        write("## 第三周评审\n\n- 配色通过。\n", under: demo, ["文稿", "会议记录.md"])
        write("日期,事项,金额\n03-02,印刷打样,1200\n", under: demo, ["数据", "预算.csv"])
        write("月份,下载量\n三月,1240\n四月,1875\n", under: demo, ["数据", "统计.csv"])
        write("版式 12 栏，栏距 24 pt\n", under: demo, ["设计", "版式.txt"])
        write("版本 1.0\n", under: demo, ["发布说明.txt"])
        sh("/usr/bin/ditto", ["-c", "-k", "--norsrc", demo.lastPathComponent, archive.path], directory: work)
        sh("/usr/bin/ditto", ["-c", "-k", "--norsrc", demo.lastPathComponent, tabArchive2.path], directory: work)
        sh("/usr/bin/ditto", ["-c", "-k", "--norsrc", demo.lastPathComponent, tabArchive3.path], directory: work)

        // Build exact 81-file single-folder archive reproducing user's original screenshot.
        try! FileManager.default.createDirectory(at: singleFolderSrc, withIntermediateDirectories: true)
        let payload = Data(repeating: 0x41, count: 202_000)
        for index in 1...81 {
            let folder = index <= 25 ? "01_方案与设计" : (index <= 55 ? "02_统计分析" : "03_会议纪要")
            let dir = singleFolderSrc.appendingPathComponent(folder, isDirectory: true)
            try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = String(format: "%02d_临床资料_%02d.txt", index, index)
            try! payload.write(to: dir.appendingPathComponent(name))
        }
        sh("/usr/bin/ditto", ["-c", "-k", "--keepParent", "--norsrc", singleFolderSrc.lastPathComponent, singleFolderArchive.path], directory: work)
    }

    // MARK: Captures

    static func runAll() {
        // 1. Standard Welcome (Light) — 4 recent archives for symmetric 2x2 grid
        let recentArg = "(\"\(archive.path)\",\"\(singleFolderArchive.path)\",\"\(tabArchive2.path)\",\"\(tabArchive3.path)\")"
        launch(["-recent.archives", recentArg])
        sizeWindow(1120, 720)
        pause(1.0)
        shoot("app_welcome.png", to: standardOut)
        quit()

        // 2. Standard Settings (Light)
        launch([], foreground: true)
        tell("""
        try
            keystroke "," using command down
        end try
        """)
        let foundSettings = tell("""
        set theItems to every menu item of menu 1 of menu bar item 2 of menu bar 1
        repeat with anItem in theItems
            try
                set t to title of anItem
                if t starts with "设置" or t starts with "Settings" then
                    perform action "AXPress" of anItem
                    return t
                end if
            end try
        end repeat
        return ""
        """)
        if foundSettings.isEmpty {
            print("warning: settings menu item not found directly, waiting for Cmd+,")
        }
        _ = waitFor("settings") {
            if windows().count >= 2 { return "ok" }
            let c = tell("if (count of windows) < 2 then return \"\"\nreturn \"ok\"")
            return c.isEmpty ? nil : c
        }
        pause(1.4)
        shoot("app_settings.png", to: standardOut, smallest: true)
        quit()

        // 3. Standard Create sheet (Light)
        launch(["--ui-showcase", "open-create=\(demo.path),\(archive.path)"], foreground: true)
        sizeWindow(1120, 720)
        _ = waitFor("create sheet", timeout: 25) {
            if windows().count >= 2 { return "ok" }
            let s = tell("if not (exists sheet 1 of window 1) then return \"\"\nreturn \"ok\"")
            return s.isEmpty ? nil : s
        }
        pause(1.2)
        if !tell("if exists sheet 1 of window 1 then return \"yes\"\nreturn \"\"").isEmpty {
            shootSheet("creation.png", to: standardOut)
        } else {
            shoot("creation.png", to: standardOut, smallest: true)
        }
        quit()

        // 4. Standard browsing Light & Dark (with preview + 海湾.png selected)
        for dark in [false, true] {
            launch(["-browse.viewMode", "list", "--ui-showcase", "open=\(archive.path)", "open-preview", "select=海湾.png"], dark: dark, foreground: true)
            sizeWindow(1160, 740)
            pause(2.5)
            shoot(dark ? "app_media_dark.png" : "app_media_light.png", to: standardOut)
            quit()
        }

        // 5. V3 Single-folder root (Dark & Light — exact user screenshot reproduction!)
        for dark in [true, false] {
            launch(["-browse.viewMode", "list", "--ui-showcase", "open=\(singleFolderArchive.path)", "no-preview"], dark: dark, foreground: true)
            sizeWindow(1120, 720)
            pause(1.8)
            shoot(dark ? "single_folder_dark.png" : "single_folder_light.png", to: v3Out)
            quit()
        }

        // 6. V3 Multi-tabs (3 archives, Dark & Light)
        for dark in [true, false] {
            let paths = "\(singleFolderArchive.path),\(tabArchive2.path),\(tabArchive3.path)"
            launch(["-browse.viewMode", "list", "--ui-showcase", "open=\(paths)", "no-preview"], dark: dark, foreground: true)
            sizeWindow(1120, 720)
            pause(1.8)
            shoot(dark ? "multi_tabs_dark.png" : "multi_tabs_light.png", to: v3Out)
            quit()
        }

        // 7. V3 Split Extract Menu expanded (Dark)
        launch(["-browse.viewMode", "list", "--ui-showcase", "open=\(singleFolderArchive.path)", "no-preview", "extract-menu"], dark: true, foreground: true)
        pause(2.5)
        if let mainWin = windows().sorted(by: { $0.area < $1.area }).last {
            shootRegion(windowBounds: mainWin.bounds, name: "split_extract_menu_dark.png", to: v3Out)
        } else {
            shoot("split_extract_menu_dark.png", to: v3Out)
        }
        quit()

        // 8. V3 Floating Task Capsule (collapsed & expanded, Dark)
        launch(["-browse.viewMode", "list", "--ui-showcase", "open=\(singleFolderArchive.path)", "no-preview", "capsule"], dark: true, foreground: true)
        sizeWindow(1120, 720)
        pause(1.6)
        shoot("floating_task_capsule_dark.png", to: v3Out)
        quit()

        launch(["-browse.viewMode", "list", "--ui-showcase", "open=\(singleFolderArchive.path)", "no-preview", "capsule-expanded"], dark: true, foreground: true)
        sizeWindow(1120, 720)
        pause(1.6)
        shoot("floating_task_capsule_expanded_dark.png", to: v3Out)
        quit()

        // 9. V3 Conflict Comparison Sheet (Dark & Light)
        for dark in [true, false] {
            launch(["-browse.viewMode", "list", "--ui-showcase", "open=\(singleFolderArchive.path)", "no-preview", "conflict"], dark: dark, foreground: true)
            sizeWindow(1120, 720)
            pause(1.6)
            shoot(dark ? "conflict_sheet_dark.png" : "conflict_sheet_light.png", to: v3Out)
            quit()
        }

        // 10. V3 Drop Shield overlay (Dark)
        launch(["-browse.viewMode", "list", "--ui-showcase", "open=\(singleFolderArchive.path)", "no-preview", "drop-shield"], dark: true, foreground: true)
        sizeWindow(1120, 720)
        pause(1.6)
        shoot("drop_shield_dark.png", to: v3Out)
        quit()

        // 11. V3 Narrow 840x480 responsive (Dark & Light) via deterministic in-app resize
        for dark in [true, false] {
            launch(["-browse.viewMode", "list", "--ui-showcase", "open=\(singleFolderArchive.path)", "no-preview", "size=840x480"], dark: dark, foreground: true)
            pause(2.0)
            if let mainWin = windows().sorted(by: { $0.area < $1.area }).last {
                print("narrow shot actual bounds=\(mainWin.bounds)")
            }
            shoot(dark ? "narrow_840x480_dark.png" : "narrow_840x480_light.png", to: v3Out)
            quit()
        }

        // 11b. V3 Narrow 840x480 with long Chinese fixed folder name & multi-selection
        let longFolder = work.appendingPathComponent("临床试验项目归档最终汇总目录_超长名称", isDirectory: true)
        try! FileManager.default.createDirectory(at: longFolder, withIntermediateDirectories: true)
        launch([
            "-browse.viewMode", "list", "--ui-showcase",
            "open=\(singleFolderArchive.path)", "no-preview",
            "fixed-folder=\(longFolder.path)", "select-multi", "size=840x480",
        ], dark: true, foreground: true)
        pause(2.4)
        shoot("narrow_840x480_long_folder_dark.png", to: v3Out)
        quit()
        sh("/usr/bin/defaults", ["delete", preferences, "extraction.destination"], tolerant: true)

        // 11c. V3 Mixed file-vs-folder conflict sheet (Dark)
        launch([
            "-browse.viewMode", "list", "-extraction.destination", "ask",
            "--ui-showcase", "open=\(singleFolderArchive.path)", "no-preview", "size=1120x720", "conflict-mixed",
        ], dark: true, foreground: true)
        pause(2.0)
        shoot("conflict_mixed_dark.png", to: v3Out)
        quit()

        // 11d. V3 Enhanced NSOpenPanel with isAccessoryViewDisclosed = true (Light)
        launch([
            "-browse.viewMode", "list", "-extraction.destination", "ask",
            "--ui-showcase", "open=\(singleFolderArchive.path)", "no-preview", "size=1120x720", "open-panel",
        ], dark: false, foreground: true)
        pause(3.0)
        if let mainWin = windows().sorted(by: { $0.area < $1.area }).last {
            shootRegion(windowBounds: mainWin.bounds, name: "open_panel_disclosed_light.png", to: v3Out)
        } else {
            shoot("open_panel_disclosed_light.png", to: v3Out)
        }
        if pid != 0 { kill(pid, SIGTERM); pause(0.5) }
        quit()

        // 12. V3 Gallery view (Dark)
        launch([
            "-browse.viewMode", "gallery", "-extraction.destination", "ask",
            "--ui-showcase", "open=\(archive.path)", "no-preview", "size=1120x720", "gallery",
        ], dark: true, foreground: true)
        pause(2.2)
        shoot("gallery_dark.png", to: v3Out)
        quit()
    }

    static func run() {
        guard FileManager.default.fileExists(atPath: app.path) else { fail("\(app.path) is not built") }
        if !sh("/usr/bin/pgrep", ["-x", "MacUnzip"], tolerant: true).isEmpty { fail("MacUnzip is running; quit it first") }
        if FileManager.default.fileExists(atPath: root.path) {
            try? FileManager.default.removeItem(at: root)
        }
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try! FileManager.default.createDirectory(at: standardOut, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: v3Out, withIntermediateDirectories: true)
        savePreferences()
        makeFixtures()
        runAll()
        quit()
        restore()
        try? FileManager.default.removeItem(at: root)
    }
}

Capture.run()
