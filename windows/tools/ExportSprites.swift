import Cocoa

// Renders the mascot's animations with the Mac app's own drawing code (Sources/Mascot.swift) into
// sprite sheets for the Windows app, so both look exactly the same. Run ./windows/tools/export-sprites.sh.
//
// Output (windows/ClaudeViernes/Assets/sprites):
//   <scene>.png    frames in a grid, `cols` per row, each frameW x frameH pixels (3x the 80x30 pt stage:
//                  the mascot with its props, the laptop, book, flag...)
//   sprites.json   fps, frame size, and per scene: frame count and the frame a loop restarts from
//   tray.png       64x64 still of the mascot, for the tray icon
//   ../app.ico     the app icon (16-256 px), from assets/icon_1024.png

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let iconSource = URL(fileURLWithPath: CommandLine.arguments[2])
let fps = 15.0
let scale: CGFloat = 3
let pt = CGSize(width: 80, height: 30)
let frameW = Int(pt.width * scale), frameH = Int(pt.height * scale)
let cols = 15

struct Job { var key: String; var seconds: Double; var loopFrom: Double; var scene: (Double) -> Scene }

func scene(_ mood: Mood, _ t: Double, activity: Activity = .build, night: Bool = false, celebration: Celebration = .normal) -> Scene {
    var s = Scene(mood: mood, t: t, title: "", subtitle: "")
    s.activity = activity
    s.workSecs = 30 + t
    s.night = night
    s.celebration = celebration
    return s
}

var jobs: [Job] = [
    Job(key: "idle", seconds: 14.6, loopFrom: 0) { scene(.idle, $0) },
    Job(key: "sleep", seconds: 6, loopFrom: 0) { scene(.idle, $0, night: true) },
    Job(key: "waiting", seconds: 3.6, loopFrom: 0) { scene(.waiting, $0) },
]
for a in Activity.allCases {
    jobs.append(Job(key: "work-\(a)", seconds: 6, loopFrom: 0) { scene(.working, $0, activity: a) })
}
// A fright when a command fails: 3 s, played once (the app goes back to the activity after it).
jobs.append(Job(key: "oops", seconds: Renderer.oopsDuration, loopFrom: 0) { t in
    var s = scene(.working, t, activity: .command)
    s.oops = t
    return s
})
// A coffee break on long jobs: the 4.5 s sip the Mac plays every 22 s after 10 minutes.
jobs.append(Job(key: "coffee", seconds: 4.5, loopFrom: 0) { t in
    var s = scene(.working, 17.5 + t, activity: .command)
    s.workSecs = 700
    return s
})
for (name, c) in [("normal", Celebration.normal), ("commit", .commit), ("push", .push), ("tests", .tests)] {
    // Played once from the start, then the last 3 s loop (the flag keeps waving).
    jobs.append(Job(key: "done-\(name)", seconds: 6, loopFrom: 3) { scene(.done, $0, celebration: c) })
}

func render(_ size: CGSize, scale: CGFloat, _ draw: (CGContext) -> Void) -> CGImage {
    let w = Int(size.width * scale), h = Int(size.height * scale)
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(h))   // the renderer draws top-down, like the flipped views on the Mac
    c.scaleBy(x: scale, y: -scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
    draw(c)
    NSGraphicsContext.restoreGraphicsState()
    return c.makeImage()!
}

func png(_ img: CGImage) -> Data {
    NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
}

var manifest: [String: Any] = ["fps": fps, "frameW": frameW, "frameH": frameH, "cols": cols]
var scenes: [String: Any] = [:]
for job in jobs {
    let n = Int((job.seconds * fps).rounded())
    let rows = (n + cols - 1) / cols
    let sheet = CGContext(data: nil, width: cols * frameW, height: rows * frameH, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for i in 0..<n {
        let t = Double(i) / fps
        let frame = render(pt, scale: scale) { c in
            Renderer.draw(c, bounds: CGRect(origin: .zero, size: pt), scene: job.scene(t), compact: false)   // no title: just the stage
        }
        let x = (i % cols) * frameW, y = (rows - 1 - i / cols) * frameH   // CGContext rows count from the bottom
        sheet.draw(frame, in: CGRect(x: x, y: y, width: frameW, height: frameH))
    }
    try! png(sheet.makeImage()!).write(to: out.appendingPathComponent("\(job.key).png"))
    scenes[job.key] = ["frames": n, "loopFrom": Int((job.loopFrom * fps).rounded())]
    print("\(job.key): \(n) frames")
}
manifest["scenes"] = scenes
let json = try! JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
try! json.write(to: out.appendingPathComponent("sprites.json"))

// Tray icon: the idle mascot, square, on transparent.
let tray = render(CGSize(width: 64, height: 64), scale: 1) { c in
    Renderer.draw(c, bounds: CGRect(x: -2, y: 11, width: 66, height: 43), scene: scene(.idle, 0), compact: true)
}
try! png(tray).write(to: out.appendingPathComponent("tray.png"))

// App icon: an .ico holding PNG images (supported since Windows Vista).
guard let big = NSImage(contentsOf: iconSource) else { fatalError("no icon at \(iconSource.path)") }
let sizes = [16, 24, 32, 48, 64, 128, 256]
var entries: [Data] = []
for s in sizes {
    let img = render(CGSize(width: s, height: s), scale: 1) { _ in
        // flipped context: draw the icon upright
        big.draw(in: NSRect(x: 0, y: 0, width: s, height: s), from: .zero, operation: .copy, fraction: 1,
                 respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
    }
    entries.append(png(img))
}
var ico = Data()
func le16(_ v: Int) { var x = UInt16(v).littleEndian; ico.append(Data(bytes: &x, count: 2)) }
func le32(_ v: Int) { var x = UInt32(v).littleEndian; ico.append(Data(bytes: &x, count: 4)) }
le16(0); le16(1); le16(sizes.count)
var offset = 6 + 16 * sizes.count
for (s, d) in zip(sizes, entries) {
    ico.append(UInt8(s >= 256 ? 0 : s)); ico.append(UInt8(s >= 256 ? 0 : s)); ico.append(0); ico.append(0)
    le16(1); le16(32); le32(d.count); le32(offset)
    offset += d.count
}
entries.forEach { ico.append($0) }
try! ico.write(to: out.deletingLastPathComponent().appendingPathComponent("app.ico"))
print("tray.png, app.ico written")
