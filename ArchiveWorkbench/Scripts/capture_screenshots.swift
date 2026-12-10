#!/usr/bin/env swift
// Captures the screenshots the home page shows: the welcome screen, the
// settings, browsing in light and in dark appearance, and the create dialog.
// Everything in them is fictional and made here. The app opens in the
// background (it never takes the focus from what you are doing) with its
// recent archives left out, and only its own windows are captured, by window
// id — never whatever else is on screen. It starts as on a first launch — its
// preferences are saved, cleared, and put back afterwards.
//
// The app is driven through what assistive technology sees of it: a button is
// found by the sentence it says when asked, or by the symbol it shows.
//
// usage: swift Scripts/capture_screenshots.swift [MacUnzip.app] [light|dark|en]
//        light (default) is the Chinese welcome, settings, create and browsing
//        screens, dark the dark browsing screen, en the English ones.
// The terminal running it needs Accessibility and Screen Recording permission.

import AppKit
import CoreGraphics
import Foundation
import ImageIO

enum Capture {
    static let arguments = Array(CommandLine.arguments.dropFirst())
    static let script = URL(fileURLWithPath: CommandLine.arguments[0])
    static let output = script.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Assets/screenshots", isDirectory: true)
    static let app = arguments.first { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: $0) }
        ?? URL(fileURLWithPath: "build/dd/Build/Products/Debug/MacUnzip.app")
    static let english = arguments.contains("en")

    /// Where the demo is made. Not the account's own temporary folder: the
    /// create sheet shows the path of what it holds, and in a screenshot that
    /// name is a row of letters that says nothing. `/private/tmp` belongs to
    /// everyone, so what stands there is touched only when the snapshot of the
    /// preferences says an earlier run of this script put it there.
    static let root = URL(fileURLWithPath: "/private/tmp/MacUnzip 示例", isDirectory: true)
    static let preferences = "com.smkzw.MacUnzip"
    static let snapshot = root.appendingPathComponent("Preferences.plist")
    /// Set once the preferences are in the snapshot: only then may they be replaced.
    static var saved = false
    /// The folder the demo sits in: its is the name the create sheet suggests.
    static let work = root.appendingPathComponent("项目文件", isDirectory: true)
    /// The project that is zipped, and the files of the create sheet.
    static let demo = work.appendingPathComponent("示例项目", isDirectory: true)
    static let archive = work.appendingPathComponent("示例项目.zip")
    static var pid: pid_t = 0
    /// The instance opened before this one, gone but not to be taken for the new one.
    static var previous: pid_t = 0

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data(("capture: " + message + "\n").utf8))
        quit()
        restore()
        try? FileManager.default.removeItem(at: root)
        exit(1)
    }

    /// The preferences as they were before the capture. Nothing is touched
    /// unless they are known to be in the snapshot.
    static func restore() {
        guard saved else { return }
        sh("/usr/bin/defaults", ["delete", preferences], tolerant: true)
        if FileManager.default.fileExists(atPath: snapshot.path) {
            sh("/usr/bin/defaults", ["import", preferences, snapshot.path])
        }
    }

    /// A build of the app shares the installed one's preferences, which hold
    /// what was opened lately and how the list's columns were left. They are
    /// saved, then cleared, so that the capture starts as on a first launch.
    static func savePreferences() {
        if !sh("/usr/bin/defaults", ["read", preferences], tolerant: true).isEmpty {
            sh("/usr/bin/defaults", ["export", preferences, snapshot.path])
            print("preferences saved to \(snapshot.path); if this is cut short, put them back with:\n"
                + "  defaults import \(preferences) \(snapshot.path)")
        }
        saved = true
        sh("/usr/bin/defaults", ["delete", preferences], tolerant: true)
    }

    /// Runs a command and returns what it printed. `tolerant` keeps the output
    /// of a command that failed, as "" — the app is asked before it is there.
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

    /// An AppleScript with the app's process in context. "" when it could not run.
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

    /// Asks `body` until it answers, or gives up.
    static func waitFor(_ what: String, timeout: TimeInterval = 20, _ body: () -> String?) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let answer = body(), !answer.isEmpty { return answer }
            Thread.sleep(forTimeInterval: 0.25)
        }
        fail("timed out waiting for \(what)")
    }

    static func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    // MARK: Launch

    /// Opens the app in the background, whatever the system appearance and
    /// language are and without the archives opened lately.
    static func launch(_ arguments: [String], dark: Bool = false) {
        var launching = [
            "-AppleLanguages", english ? "(en)" : "(zh-Hans)",
            "-recent.archives", "()",
            dark ? "-AppleInterfaceStyle" : "-NSRequiresAquaSystemAppearance", dark ? "Dark" : "YES",
        ]
        launching += arguments
        sh("/usr/bin/open", ["-g", "-n", app.path, "--args"] + launching)
        pid = Int32(waitFor("the app to start", timeout: 40) {
            let running = sh("/usr/bin/pgrep", ["-x", "MacUnzip"], tolerant: true).split(separator: "\n")
            return running.first { Int32($0) != previous }.map(String.init)
        }) ?? 0
        _ = waitFor("the window", timeout: 40) {
            tell("if (count of windows) is 0 then return \"\"\nget name of window 1")
        }
        pause(0.8)
    }

    static func quit() {
        guard pid != 0, kill(pid, 0) == 0 else { return }
        // Asked by its own process, not killed: the app sweeps what it unpacked when it
        // quits. Not by bundle identifier either: the installed app answers to that too.
        NSRunningApplication(processIdentifier: pid)?.terminate()
        let deadline = Date().addingTimeInterval(10)
        while kill(pid, 0) == 0, Date() < deadline { pause(0.2) }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        previous = pid
        pid = 0
        // Launch Services takes a moment to see the instance gone.
        pause(1)
    }

    // MARK: Window

    /// Puts the window at a known size: the home page shows all three alike.
    static func sizeWindow() {
        let screen = CGDisplayBounds(CGMainDisplayID())
        let width = min(1340, screen.maxX - 120), height = min(960, screen.maxY - 120)
        tell("""
        set position of window 1 to {60, 60}
        set size of window 1 to {\(Int(width)), \(Int(height))}
        """)
        pause(1.2)
    }

    static func windows() -> [(id: Int, area: Int)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard (window[kCGWindowOwnerPID as String] as? Int) == Int(pid),
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let id = window[kCGWindowNumber as String] as? Int,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            return (id, Int(bounds["Width", default: 0] * bounds["Height", default: 0]))
        }
    }

    /// A window of the app, and nothing else.
    static func shoot(_ name: String, smallest: Bool = false) {
        let sorted = windows().sorted { $0.area < $1.area }
        guard let target = smallest ? sorted.first : sorted.last else { fail("no window to capture for \(name)") }
        sh("/usr/sbin/screencapture", ["-x", "-l", String(target.id), output.appendingPathComponent(name).path])
        print("captured \(name)")
    }

    /// The dialog that hangs from the window, and nothing of the window around
    /// it. The capture of a sheet is the capture of its window, so it is cut
    /// to where the sheet is on it.
    static func shootSheet(_ name: String) {
        let sorted = windows().sorted { $0.area < $1.area }
        guard let target = sorted.last else { fail("no window to capture for \(name)") }
        let frame = tell("set p to position of sheet 1 of window 1\nset s to size of sheet 1 of window 1\nreturn (item 1 of p as text) & \",\" & (item 2 of p as text) & \",\" & (item 1 of s as text) & \",\" & (item 2 of s as text)")
        let origin = tell("set p to position of window 1\nreturn (item 1 of p as text) & \",\" & (item 2 of p as text)")
        let parts = frame.split(separator: ",").compactMap { Double($0) }
        let corner = origin.split(separator: ",").compactMap { Double($0) }
        let window = tell("set s to size of window 1\nreturn (item 1 of s as text) & \",\" & (item 2 of s as text)").split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4, corner.count == 2, window.count == 2 else { fail("no sheet to capture for \(name): \(frame) at \(origin), window \(window)") }
        let temporary = root.appendingPathComponent("sheet-window.png")
        sh("/usr/sbin/screencapture", ["-x", "-l", String(target.id), temporary.path])
        cut(
            temporary, of: CGSize(width: window[0], height: window[1]),
            to: NSRect(x: parts[0] - corner[0], y: parts[1] - corner[1], width: parts[2], height: parts[3]),
            as: output.appendingPathComponent(name)
        )
        print("captured \(name)")
    }

    /// The part of a window's capture at `frame`, in points from the window's
    /// corner. `of` is the window's size in points, from which the capture's
    /// scale follows.
    static func cut(_ image: URL, of window: CGSize, to frame: NSRect, as to: URL) {
        guard let source = CGImageSourceCreateWithURL(image as CFURL, nil),
              let whole = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("\(image.lastPathComponent) could not be read") }
        // Around the window the capture has the room of its shade, which is nothing: black.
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
        let cut = CGRect(
            x: (Double(left) + frame.minX * scale).rounded(.down), y: (Double(top) + frame.minY * scale).rounded(.down),
            width: (frame.width * scale).rounded(.down), height: (frame.height * scale).rounded(.down)
        )
        guard let part = whole.cropping(to: cut) else { fail("\(image.lastPathComponent) could not be cut") }
        let destination = CGImageDestinationCreateWithURL(to as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, part, nil)
        CGImageDestinationFinalize(destination)
    }

    // MARK: Assistive technology

    /// Presses the buttons of the window's content that say `mark` when asked, or show it as their symbol.
    static func press(_ mark: String) {
        tell("""
        set els to entire contents of group 1 of window 1
        repeat with e in els
            try
                if (role of e) is "AXButton" then
                    try
                        if (value of attribute "AXHelp" of e) as text is "\(mark)" then perform action "AXPress" of e
                    end try
                    try
                        if (value of attribute "AXIdentifier" of e) as text is "\(mark)" then perform action "AXPress" of e
                    end try
                end if
            end try
        end repeat
        """)
    }

    /// Whether a button of the window's content says `mark` when asked.
    static func hasButton(_ mark: String) -> Bool {
        !tell("""
        set els to entire contents of group 1 of window 1
        repeat with e in els
            try
                if (role of e) is "AXButton" then
                    if (value of attribute "AXHelp" of e) as text is "\(mark)" then return "yes"
                end if
            end try
        end repeat
        return ""
        """).isEmpty
    }

    // MARK: Pictures

    /// A landscape that was never photographed: sky, ridges in haze, water.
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
        // Each ridge is nearer, and darker, than the one behind it.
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

    /// The archive that is browsed: a small project of made-up files, its
    /// pictures at the top so that one of them can be picked for the preview.
    static func makeDemo() {
        try! FileManager.default.createDirectory(at: demo, withIntermediateDirectories: true)
        func write(_ text: String, _ path: [String]) {
            let url = path.reduce(demo) { $0.appendingPathComponent($1) }
            try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! text.write(to: url, atomically: true, encoding: .utf8)
        }
        landscape("晨雾.png", sky: (0x6E9AAF, 0xE4EEF0), glow: 0xFFFFFF, ridges: [0xBFD5D8, 0x8FB3B8, 0x5E8892, 0x375E6C], water: (0xA9CBD1, 0x2F5A6B), seed: 1)
        landscape("海湾.png", sky: (0x5FBEEB, 0xEAF7FF), glow: 0xFFFFFF, ridges: [0xB9D8CF, 0x86B2A2, 0x4F8A7C, 0x2C5D57], water: (0x7FD0E8, 0x1B6E96), seed: 4)
        landscape("山径.png", sky: (0x4B2A73, 0xFF8A5C), glow: 0xFFD08A, ridges: [0xE09A8A, 0xA9667A, 0x6C3F66, 0x35244B], water: (0xFFA470, 0x4A2C5E), seed: 7)
        landscape("湖心.png", sky: (0x1F6F8B, 0xBFE8D8), glow: 0xF3FFF4, ridges: [0xA8D8C8, 0x6FB3A4, 0x3D857F, 0x1F5A5B], water: (0x9FE0D0, 0x14505A), seed: 2)
        landscape("沙丘.png", sky: (0xF2B56B, 0xFDF0D5), glow: 0xFFF7E0, ridges: [0xEBC48F, 0xD9A05B, 0xB9773F, 0x8C5230], water: (0xF6D9A8, 0xA9663F), seed: 5)
        landscape("雪岭.png", sky: (0x6D8FB3, 0xF2F6FA), glow: 0xFFFFFF, ridges: [0xD5E2EC, 0xA9BFD3, 0x7A97B5, 0x4A6687], water: (0xDCEAF4, 0x5B7A9C), seed: 9)
        write("""
        # 示例项目

        这是一个虚构的项目，只用于演示压缩包的浏览与预览。

        ## 内容

        - 六张插画：晨雾、海湾、山径、湖心、沙丘、雪岭
        - `文稿/`：项目说明、进度与会议记录
        - `数据/`：预算与统计

        """, ["文稿", "README.md"])
        write("三月第一周：确定配色与版式。\n三月第二周：完成插画的第一稿。\n三月第三周：评审，记录见会议记录。\n", ["文稿", "进度.txt"])
        write("## 第三周评审\n\n- 配色通过。\n- 山径的远山再淡一些。\n- 预算见数据表。\n", ["文稿", "会议记录.md"])
        write("日期,事项,金额\n03-02,印刷打样,1200\n03-09,字体授权,2400\n03-16,样品制作,860\n", ["数据", "预算.csv"])
        write("月份,下载量\n三月,1240\n四月,1875\n五月,2031\n", ["数据", "统计.csv"])
        write("版式 12 栏，栏距 24 pt\n标题 32 pt，正文 14 pt\n图片圆角 12 pt，卡片圆角 16 pt\n", ["设计", "版式.txt"])
        write("""
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="200" height="200">
          <circle cx="100" cy="100" r="84" fill="seagreen"/>
          <path d="M48 128 L86 76 L112 110 L134 84 L156 128 Z" fill="wheat"/>
        </svg>
        """, ["设计", "标志.svg"])
        write("版本 1.0\n- 首次发布。\n", ["发布说明.txt"])
        sh("/usr/bin/ditto", ["-c", "-k", "--norsrc", demo.lastPathComponent, archive.path], directory: work)
    }

    // MARK: Screens

    static func welcome() {
        launch([])
        sizeWindow()
        shoot(english ? "app_welcome_en.png" : "app_welcome.png")
        quit()
    }

    /// The settings window, opened by the window's own command where assistive
    /// technology finds it. The app is not brought forward by it.
    static func settings() {
        launch([])
        tell("""
        set theItems to every menu item of menu 1 of menu bar item 2 of menu bar 1
        repeat with anItem in theItems
            try
                if (title of anItem) starts with "\(english ? "Settings" : "设置")" then
                    perform action "AXPress" of anItem
                    exit repeat
                end if
            end try
        end repeat
        """)
        _ = waitFor("the settings window") { tell("if (count of windows) < 2 then return \"\"\nreturn \"settings\"") }
        pause(2)
        shoot(english ? "app_settings_en.png" : "app_settings.png", smallest: true)
        quit()
    }

    static func browsing(dark: Bool) {
        launch(["-browse.viewMode", "list", "--finder-action", "--finder-open", archive.path], dark: dark)
        sizeWindow()
        _ = waitFor("the list of entries", timeout: 30) {
            tell("""
            set t to table 1 of scroll area 2 of group 1 of window 1
            if (count of rows of t) is 0 then return ""
            return "rows"
            """)
        }
        pause(0.8)
        // The pane is opened with the window's own button, as it is by hand: the one that shows the pane's symbol.
        press("sidebar.right")
        _ = waitFor("the preview pane") { hasButton(english ? "Info" : "信息") ? "pane" : "" }
        pause(0.8)
        let chosen = tell("""
        set t to table 1 of scroll area 2 of group 1 of window 1
        repeat with i from 1 to count of rows of t
            set r to row i of t
            try
                if (value of static text 1 of UI element 1 of r) contains "海湾" then
                    set selected of r to true
                    return "row " & i
                end if
            end try
        end repeat
        return ""
        """)
        if chosen.isEmpty { fail("the picture is not in the list") }
        pause(2.5)
        let name = english ? "app_media_\(dark ? "dark" : "light")_en.png" : "app_media_\(dark ? "dark" : "light").png"
        shoot(name)
        quit()
    }

    static func creating() {
        launch(["--finder-action", "--finder-compress", demo.path, archive.path])
        sizeWindow()
        _ = waitFor("the create sheet") { tell("if not (exists sheet 1 of window 1) then return \"\"\nreturn \"sheet\"") }
        pause(1.5)
        shootSheet(english ? "creation_en.png" : "creation.png")
        quit()
    }

    static func run() {
        guard FileManager.default.fileExists(atPath: app.path) else { fail("\(app.path) is not built") }
        if !sh("/usr/bin/pgrep", ["-x", "MacUnzip"], tolerant: true).isEmpty { fail("MacUnzip is running; quit it first") }
        if FileManager.default.fileExists(atPath: root.path) {
            guard FileManager.default.fileExists(atPath: snapshot.path) else {
                fail("\(root.path) is there already and was not made by this script")
            }
            // A run that was cut short leaves what it had made; the preferences are in the snapshot, made again below.
            try? FileManager.default.removeItem(at: work)
        } else {
            try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try! FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        savePreferences()
        makeDemo()
        let mode = arguments.first { ["light", "dark", "en"].contains($0) } ?? "light"
        if mode != "dark" {
            welcome()
            settings()
            creating()
        }
        browsing(dark: mode == "dark")
        quit()
        restore()
        try? FileManager.default.removeItem(at: root)
    }
}

Capture.run()
