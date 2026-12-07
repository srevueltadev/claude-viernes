import Cocoa
import QuartzCore

// The mascot is built only from rectangles (same idea as the Codrops article), in a
// 1-unit grid where the body spans x 6...100 and the feet touch the ground at y = 84.
// Everything is drawn procedurally every frame from the current mood + elapsed time.

enum Mood: String { case idle, working, waiting, done }

struct ArmPose { var dx: CGFloat = 0; var dy: CGFloat = 0; var rot: CGFloat = 0 }
enum EyeStyle { case normal, focused, happy }

struct Pose {
    var gx: CGFloat = 0, gy: CGFloat = 0
    var bodyDX: CGFloat = 0, bodyDY: CGFloat = 0, bodyRot: CGFloat = 0, bodySY: CGFloat = 1
    var eyeDX: CGFloat = 0, eyeDY: CGFloat = 0, blink: CGFloat = 1, eyes: EyeStyle = .normal
    var lArm = ArmPose(), rArm = ArmPose()
    var legRot: [CGFloat] = [0, 0, 0, 0]
    var legSY: [CGFloat] = [1, 1, 1, 1]
    var legLift: [CGFloat] = [0, 0, 0, 0]
    var rArmHidden = false
    var rArmReach: CGFloat = 0    // extra arm length out to the right (the arm stays rooted in the body)
    var legUpperDX: CGFloat = 0
    var legHipPivot = false       // walking: legs swing from the hip (and get clipped by the ground)   // two-part legs: feet stay planted, the upper part sways with the body
}

struct Scene {
    var mood: Mood
    var t: Double          // seconds since this mood started
    var title: String
    var subtitle: String
    var activity: Activity = .build          // what Claude is doing (working)
    var workSecs: Double = 0                 // how long this turn has been going (coffee, tiredness)
    var heavy = false                        // context 80%+ full: the mascot sweats
    var night = false                        // late at night: idle becomes sleeping
    var celebration: Celebration = .normal   // done: what this turn achieved
    var oops: Double? = nil                  // working: seconds since a tool failed (a fright for a few seconds)
}

/// What Claude is doing, from the tool it is using.
enum Activity: CaseIterable {
    case build, read, write, command, web, search, agent, think

    static func from(tool: String) -> Activity {
        switch tool {
        case "Bash", "BashOutput", "KillShell", "Monitor": return .command
        case "Edit", "MultiEdit", "Write", "NotebookEdit", "TodoWrite", "mcp__ccd_turn__update_plan": return .write
        case "Read": return .read
        case "Grep", "Glob", "LS", "ToolSearch": return .search
        case "WebFetch", "WebSearch": return .web
        case "Task", "Agent": return .agent
        case "": return .think
        default:
            let t = tool.lowercased()
            if t.contains("browser") || t.contains("chrome") || t.contains("fetch") { return .web }
            if t.contains("search") || t.contains("find") { return .search }
            return .build
        }
    }
}

enum Celebration { case normal, commit, push, tests }

// MARK: - Geometry & palette

private enum G {
    // Same proportions as the reference (Codrops article): one ~11-unit "pixel" grid.
    // Outer legs line up with the body's edges; arms are leg-width blocks on each side.
    static let body = CGRect(x: 11, y: 0, width: 85, height: 60)
    // Hands are 22x22 squares centred on the body edge: at rest half is tucked inside the
    // body (11 wide showing); when an arm moves, the whole square swings out.
    static let lArm = CGRect(x: 0, y: 22, width: 22, height: 22)
    static let rArm = CGRect(x: 85, y: 22, width: 22, height: 22)
    static let lPivot = CGPoint(x: 11, y: 33)
    static let rPivot = CGPoint(x: 96, y: 33)
    static let eyeX: [CGFloat] = [20, 76]
    static let eyeY: CGFloat = 12, eyeSize: CGFloat = 11
    static let legX: [CGFloat] = [11, 32, 64, 85]
    static let legW: CGFloat = 11, hip: CGFloat = 60, ground: CGFloat = 86
    static let bodyPivot = CGPoint(x: 53.5, y: 60)
    // vertical units visible in the bar: -21 ... 89
    static let viewTop: CGFloat = -21, viewUnits: CGFloat = 110
}

private func rgb(_ v: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

private enum C {
    static let clay = rgb(0xD97757)
    static let eye = rgb(0x2A1B16)
    static let wood = rgb(0x8A5A3B)
    static let steel = rgb(0xA7AFB8)
    static let steelDark = rgb(0x7D858F)
    static let brick = rgb(0xC9B8A6)
    static let brickNew = rgb(0xF0DCC4)
    static let pole = rgb(0xD9D4CB)
    static let gold = rgb(0xF2C14E)
    static let ink = rgb(0x1E1E1E)
    static let flagDark = rgb(0x4A4A4A)   // visible on the black Touch Bar
    static let paper = rgb(0xF4F1EA)
    static let confetti: [CGColor] = [0xD97757, 0xF2C14E, 0x6FB7E8, 0x8BD17C, 0xE86FA8, 0xF4F1EA].map(rgb)
}

// MARK: - Easing / helpers (GSAP-style)

private func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
private func seg(_ t: Double, _ a: Double, _ b: Double) -> Double { clamp01((t - a) / (b - a)) }
private func power2Out(_ x: Double) -> Double { 1 - (1 - x) * (1 - x) }
private func power2InOut(_ x: Double) -> Double { x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2 }
private func power3In(_ x: Double) -> Double { x * x * x }
private func lerp(_ a: Double, _ b: Double, _ k: Double) -> Double { a + (b - a) * k }
private func rad(_ deg: CGFloat) -> CGFloat { deg * .pi / 180 }
private func fmod(_ a: Double, _ b: Double) -> Double { let r = a.truncatingRemainder(dividingBy: b); return r < 0 ? r + b : r }

/// Tiny deterministic RNG so particles look random but stay stable frame to frame.
private struct LCG {
    var s: UInt64
    init(_ seed: Int) { s = UInt64(truncatingIfNeeded: seed &* 2654435761 &+ 1013904223) | 1 }
    mutating func next() -> Double {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Double((s >> 33) & 0xFFFFFF) / Double(0xFFFFFF)
    }
}

// MARK: - Poses per mood

private func breathe(_ p: inout Pose, _ t: Double) {
    let b = sin(t * 2 * .pi / 2.8)
    p.bodySY = 1 + 0.02 * CGFloat(b)
    p.lArm.dy -= 0.7 * CGFloat(b)
    p.rArm.dy -= 0.7 * CGFloat(b)
}

private func blink(_ p: inout Pose, _ t: Double) {
    let bt = fmod(t, 3.7)
    if bt > 3.56 || (Int(t / 3.7) % 3 == 2 && bt > 3.30 && bt < 3.42) { p.blink = 0.15 }
}

/// Lean left (k < 0) or right (k > 0): eyes, body and legs move in one beat.
private func lean(_ p: inout Pose, _ k: Double) {
    let a = CGFloat(abs(k)), s: CGFloat = k < 0 ? -1 : 1
    p.eyeDX += 3 * s * a
    p.bodyRot += 3 * s * a
    p.bodyDX += 3 * s * a
    p.bodyDY -= 5 * a
    let rot: [CGFloat] = k < 0 ? [-7, -8, -8, -9] : [9, 8, 8, 7]
    let sy: [CGFloat] = k < 0 ? [0.35, 0.3, 0.2, 0.15] : [0.15, 0.2, 0.3, 0.35]
    for i in 0..<4 { p.legRot[i] += rot[i] * a; p.legSY[i] += sy[i] * a }
}

// Idle, based on the "Walking Claude" clip: look around (lean left, lean right), look down,
// a small hop, then a crouched scuttle to the right where the lowered body pushes the legs
// into the ground clip so only stubs show. Then the same on the other side, walking back.
private let walkDistance: CGFloat = 70
private let lookDuration = 3.4     // lean L, lean R, settle, look down, hop
private let walkDuration = 1.5
private let restDuration = 0.6      // short pause before looking around (walk starts at 4 s)
private let restAfterWalk = 1.8    // breathe and blink after arriving
private let idleHalf = restDuration + lookDuration + walkDuration + restAfterWalk
private let idleLoop = idleHalf * 2

private func power3InOut(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
private func sineOut(_ x: Double) -> Double { sin(x * .pi / 2) }
private func power1InOut(_ x: Double) -> Double { power2InOut(x) * 0.5 + x * 0.5 }

private func idlePose(_ t: Double) -> Pose {
    var p = Pose()
    let lt = fmod(t, idleLoop)
    let goingBack = lt >= idleHalf
    let u = goingBack ? lt - idleHalf : lt        // time within this half
    let dir: CGFloat = goingBack ? -1 : 1         // walking direction for this half
    let startX: CGFloat = goingBack ? walkDistance : 0
    p.gx = startX

    if u < restDuration {
        // Quiet moment: breathe and blink.
        breathe(&p, u)
        blink(&p, t)
        return p
    }
    let v = u - restDuration
    if v < lookDuration {
        // Lean left, hold; lean right, hold; settle with eyes down; hop.
        var k = 0.0
        if v < 1.0 { k = -power2Out(seg(v, 0, 0.35)) }
        else if v < 2.0 { k = lerp(-1, 1, power2InOut(seg(v, 1.0, 1.35))) }
        else { k = 1 - power2Out(seg(v, 2.0, 2.3)) }
        lean(&p, k)
        if v < 2.3 { blink(&p, t) }
        if v >= 2.3 { p.eyeDY = CGFloat(4 * power2Out(seg(v, 2.3, 2.45))) }  // look down
        if v >= 2.55 && v < 2.65 {                                           // crouch, gathering
            let c = power3In(seg(v, 2.55, 2.65))
            p.bodyDY = CGFloat(8 * c); p.lArm.dy = CGFloat(4 * c); p.rArm.dy = CGFloat(4 * c)
        } else if v >= 2.65 && v < 3.15 {                                    // the hop
            let h = v < 2.9 ? sineOut(seg(v, 2.65, 2.9)) : 1 - power3In(seg(v, 2.9, 3.15))
            p.gy = CGFloat(-14 * h)
            p.gx += dir * CGFloat(6 * seg(v, 2.65, 3.15))
        } else if v >= 3.15 {                                                // land low into the walk
            let c = power2Out(seg(v, 3.15, 3.4))
            p.gx += dir * 6
            p.bodyDY = CGFloat(9 * c); p.lArm.dy = CGFloat(-2 * c); p.rArm.dy = CGFloat(-2 * c)
            p.legHipPivot = true
            p.eyeDY = CGFloat(4 * (1 - c))
            p.eyeDX = 4 * dir * CGFloat(c)
        }
        return p
    }
    // Crouched scuttle: the body stays low, legs swing from the hip in alternating pairs.
    let w = v - lookDuration
    if w < walkDuration {
        let prog = power1InOut(seg(w, 0, walkDuration - 0.2))
        p.gx += dir * (6 + (walkDistance - 6) * CGFloat(prog))
        p.legHipPivot = true
        let phase = w / 0.26 * 2 * .pi
        let standUp = seg(w, walkDuration - 0.2, walkDuration)
        let low = 9 * (1 - power2Out(standUp))
        p.bodyDY = CGFloat(low + 1.5 * abs(sin(phase)) * (1 - standUp))
        p.eyeDX = 4 * dir
        for i in 0..<4 {
            let s = sin(phase + (i % 2 == 0 ? 0 : .pi)) * (1 - standUp)
            // Alternate pairs: one pair lifts clear of the ground while the other is planted.
            // (The legs reach below the ground while crouched, so lift from the crouch depth.)
            let up: CGFloat = s > 0.15 ? 7 : 0
            p.legLift[i] = CGFloat(low) + up
        }
        p.lArm.dy = CGFloat(-2 * (1 - standUp)); p.rArm.dy = p.lArm.dy
    } else {
        p.gx = startX + dir * walkDistance
        breathe(&p, w - walkDuration)
        blink(&p, t)
    }
    return p
}

private let hammerPeriod = 0.72
private let hammerImpact = 0.58

private func hammerAngle(_ u: Double) -> Double {
    if u < 0.34 { return lerp(95, -35, power2Out(u / 0.34)) }               // wind up
    if u < 0.48 { return -35 - 5 * sin(.pi * (u - 0.34) / 0.14) }           // anticipation
    if u < hammerImpact { return lerp(-35, 95, power3In((u - 0.48) / 0.10)) } // strike
    return 95 - 10 * sin(.pi * (u - hammerImpact) / (hammerPeriod - hammerImpact)) // rebound
}

private func workingPose(_ t: Double) -> Pose {
    var p = Pose()
    let u = fmod(t, hammerPeriod)
    let ang = hammerAngle(u)
    p.rArm.rot = CGFloat(ang)
    p.bodyRot = CGFloat((ang - 30) / 65 * 2.5)
    p.bodyDX = CGFloat((ang - 30) / 65 * 1.5)
    if u >= hammerImpact {
        let k = 1 - (u - hammerImpact) / (hammerPeriod - hammerImpact)
        p.bodySY = 1 - 0.05 * CGFloat(k)
        p.lArm.dy = 2 * CGFloat(k)
    }
    p.eyes = .normal                 // eyes fully open while working
    p.eyeDX = 3
    p.rArmReach = 11                 // hammer arm is longer: reaches a full square out of the body
    for i in 0..<4 { p.legRot[i] = p.bodyRot * 0.8 }
    return p
}

private func waitingPose(_ t: Double) -> Pose {
    var p = Pose()
    breathe(&p, t)
    blink(&p, t)
    p.eyeDY = -2
    // Shrug: both hands fully out (whole 22x22 squares, touching the body). They pop up with
    // the shoulders, hang there a beat, then drop with a little overshoot bounce and rest.
    let u = fmod(t, 1.6)
    var lift = 0.0                                   // + = up
    if u < 0.14 { lift = power2Out(u / 0.14) }                                    // quick pop up
    else if u < 0.55 { lift = 1 }                                                 // hold the shrug
    else if u < 0.68 { lift = lerp(1, -0.45, power3In(seg(u, 0.55, 0.68))) }      // drop
    else if u < 0.84 { lift = lerp(-0.45, 0.15, power2Out(seg(u, 0.68, 0.84))) }  // bounce back up
    else if u < 0.96 { lift = lerp(0.15, 0, power2InOut(seg(u, 0.84, 0.96))) }    // settle
    p.lArm.dx = -11
    p.rArm.dx = 11
    let handsLower: CGFloat = 9                      // whole shrug sits lower on the body
    p.lArm.dy += handsLower - CGFloat(8 * lift)
    p.rArm.dy += handsLower - CGFloat(8 * lift)
    p.bodyDY -= CGFloat(3 * max(0, lift))            // shoulders come up with the hands
    p.eyeDY -= CGFloat(1 * max(0, lift))
    return p
}

private let celebrateDuration = 3.0   // three full stomp cycles (24 frames x 125 ms)
private let stompFrame = 0.125

private func stompPose(_ f: Int) -> Pose {
    var p = Pose()
    p.eyes = .happy
    let m: CGFloat = f >= 4 ? -1 : 1     // frames 4...7 mirror 0...3
    switch f % 4 {
    case 0:
        p.bodyRot = -6 * m; p.bodyDX = -3 * m
        if m > 0 { p.lArm.rot = 70; p.rArm.rot = 10; p.legLift = [0, 0, 6, 6] }
        else { p.rArm.rot = -70; p.lArm.rot = -10; p.legLift = [6, 6, 0, 0] }
    case 1:
        p.gy = -11; p.bodySY = 1.04; p.lArm.rot = 78; p.rArm.rot = -78
    case 2:
        p.gy = -4; p.lArm.rot = 50; p.rArm.rot = -50
    default:
        p.bodySY = 0.92; p.lArm.rot = 20; p.rArm.rot = -20
    }
    return p
}

// Flag waver, matched to the reference clip: the pole always stays vertical and the flag is
// a sequence of drawn poses (edge-on, streaming right, streaming left, up-left), one per
// 80 ms. The hand pulls against the flag, the body sways opposite to it (feet planted), and
// the low left hand drops when the body shifts left. The first three poses (the flag rising)
// play once, then the loop repeats.
private let flagFrame = 0.08
private enum FlagShape { case limp, half, edge, right, left, leftHigh }
private struct FlagKey { let shape: FlagShape; let sway: CGFloat; let hand: CGFloat; let lhand: CGFloat }
private let flagRise: [FlagKey] = [
    FlagKey(shape: .limp, sway: 0, hand: 0, lhand: 0),
    FlagKey(shape: .half, sway: 0, hand: 0, lhand: 0),
    FlagKey(shape: .edge, sway: -2, hand: -1, lhand: 0),
]
private let flagLoop: [FlagKey] = [
    FlagKey(shape: .right, sway: -5, hand: -3, lhand: 4),
    FlagKey(shape: .right, sway: -5, hand: -4, lhand: 4),
    FlagKey(shape: .edge, sway: 0, hand: 0, lhand: 0),
    FlagKey(shape: .edge, sway: 0, hand: 0, lhand: 0),
    FlagKey(shape: .left, sway: 4, hand: 3, lhand: 0),
    FlagKey(shape: .left, sway: 4, hand: 4, lhand: 0),
    FlagKey(shape: .leftHigh, sway: 4, hand: 5, lhand: 0),
    FlagKey(shape: .leftHigh, sway: 0, hand: 5, lhand: 0),
    FlagKey(shape: .edge, sway: 0, hand: 0, lhand: 0),
]

private func flagKey(_ tf: Double) -> FlagKey {
    let step = Int(tf / flagFrame)
    return step < flagRise.count ? flagRise[step] : flagLoop[(step - flagRise.count) % flagLoop.count]
}

private func flagPose(_ tf: Double) -> Pose {
    var p = Pose()
    let k = flagKey(tf)
    p.eyes = .happy
    p.rArmHidden = true
    p.bodyDX = k.sway
    p.legUpperDX = k.sway
    p.lArm.dx = -11                            // left hand fully out: the whole 22x22 square
    p.lArm.dy = 10 + k.lhand
    return p
}

/// Flag cells for a pose as (column, row): column 0 is the pole, negative is left;
/// row 0 is level with the top of the pole and rows grow downwards. Outlines traced from
/// the reference clip (cells are ~0.4 of a leg wide, the flag ~11 cells across).
private func flagCells(_ shape: FlagShape) -> [(Int, Int)] {
    var cells: [(Int, Int)] = []
    func column(_ c: Int, _ top: Int, _ bottom: Int, ragged: Bool = false) {
        guard bottom >= top else { return }
        for r in top...bottom where !(ragged && (r - top) % 2 == 1) { cells.append((c, r)) }
    }
    switch shape {
    case .limp:                                    // hanging down the pole
        column(1, 0, 4)
        column(2, 1, 5, ragged: true)
    case .half:                                    // lifting out to the right, still drooping
        for c in 1...5 { column(c, c / 2, c / 2 + 3, ragged: c == 5) }
    case .edge:                                    // turning through: a stub left, bulk right
        column(-1, 0, 3)
        for c in 1...4 { column(c, c / 3, 5 - c / 2, ragged: c == 4) }
    case .right:                                   // streaming right, sloping down to the tip
        for c in 1...7 { let top = max(0, (c - 2) / 2); column(c, top, top + 3, ragged: c == 7) }
    case .left:                                    // streaming left, the far end curling down
        for c in 1...6 {
            let top = c <= 4 ? 0 : c - 4
            let bottom = c <= 3 ? 3 : c
            column(-c, top, bottom, ragged: c == 6)
        }
    case .leftHigh:                                // whipped up-left, far end flicked up a row
        for c in 1...7 {
            let top = c >= 4 ? -1 : 0
            let bottom = c <= 3 ? 4 : 3
            column(-c, top, bottom, ragged: c == 7)
        }
    }
    return cells
}

/// How far up the view reaches: zooms out for the flag so the pole fits in the 30 pt bar.
private func viewTop(_ sc: Scene) -> CGFloat {
    guard sc.mood == .done else { return G.viewTop }
    let celebrateTop: CGFloat = -80     // room for the reaching hand and the confetti
    if sc.t <= celebrateDuration { return celebrateTop }
    return CGFloat(lerp(Double(celebrateTop), -38, power2InOut(seg(sc.t - celebrateDuration, 0, 0.35))))
}

// MARK: - Renderer

enum Renderer {
    /// Draws the scene into `bounds` of a flipped view.
    /// `text: false` skips the title and subtitle (the full bar redraws only the mascot while they stay the same).
    static func draw(_ c: CGContext, bounds: CGRect, scene: Scene, compact: Bool, text: Bool = true) {
        let s0 = bounds.height / G.viewUnits
        let top = viewTop(scene)
        let s = bounds.height / (G.ground + 3 - top)
        let keepCentre = G.body.midX * (s0 - s)     // zooming keeps the mascot centred where it was
        let x0: CGFloat = (compact ? bounds.minX + 2 + 10 * s0 : bounds.minX + 8 + 22 * s0) + keepCentre

        if !compact && text {
            drawText(scene, x: textX(bounds), maxX: bounds.maxX - 6, bounds: bounds)
        }

        c.saveGState()
        c.clip(to: bounds)
        c.translateBy(x: x0, y: bounds.minY - top * s)
        c.scaleBy(x: s, y: s)
        if let o = scene.oops, scene.mood == .working, o < oopsDuration {
            // Something failed: a shiver that settles, sweat, and a red "!" over the head.
            let fade = 1 - o / oopsDuration
            c.translateBy(x: CGFloat(sin(o * 50) * 3 * fade), y: 0)
            drawStage(c, scene, compact: compact)
            drawSweat(c, o)
            drawOops(c, o)
        } else {
            drawStage(c, scene, compact: compact)
        }
        c.restoreGState()
    }

    static let oopsDuration = 3.0

    private static let bangGlyph = ["##", "##", "##", "##", "..", "##"]
    private static func drawOops(_ c: CGContext, _ t: Double) {
        let px: CGFloat = 5
        let hop = t < 0.2 ? CGFloat(sin(t / 0.2 * .pi / 2)) : 1
        let origin = CGPoint(x: 108, y: -20 + (1 - hop) * 8)   // beside the head, where the "?" goes
        c.setFillColor(CGColor(srgbRed: 0.91, green: 0.30, blue: 0.27, alpha: 1))
        var rects: [CGRect] = []
        for (r, row) in bangGlyph.enumerated() {
            for (col, ch) in row.enumerated() where ch == "#" {
                rects.append(CGRect(x: origin.x + CGFloat(col) * px, y: origin.y + CGFloat(r) * px, width: px, height: px))
            }
        }
        c.beginPath(); c.addRects(rects); c.fillPath()
    }

    private static func drawStage(_ c: CGContext, _ sc: Scene, compact: Bool) {
        let t = sc.t
        switch sc.mood {
        case .idle:
            if sc.night {
                drawMascot(c, sleepPose(t), bodyProp: { c in drawNightcap(c); if sc.heavy { drawSweat(c, t) } })
                drawZzz(c, t)
                return
            }
            var p = idlePose(t)
            if compact { p.gx = 0 }
            drawMascot(c, p, bodyProp: sc.heavy ? { c in drawSweat(c, t) } : nil)

        case .waiting:
            let p = waitingPose(t)
            drawMascot(c, p, bodyProp: sc.heavy ? { c in drawSweat(c, t) } : nil)
            drawBubble(c, t)

        case .working:
            drawWork(c, sc, compact: compact)

        case .done:
            confettiColors = celebrationPalette(sc.celebration)
            drawConfetti(c, t)      // behind the mascot
            if t < celebrateDuration {
                drawCelebrationProp(c, sc.celebration, t)
                drawStompSprite(c, Int(t / stompFrame) % 8)
            } else {
                let tf = t - celebrateDuration
                drawMascot(c, flagPose(tf), bodyProp: { c in drawFlag(c, tf) })
            }
        }
    }

    // MARK: Mascot

    private static func applyArm(_ c: CGContext, _ a: ArmPose, pivot: CGPoint) {
        c.translateBy(x: a.dx, y: a.dy)
        c.translateBy(x: pivot.x, y: pivot.y)
        c.rotate(by: rad(a.rot))
        c.translateBy(x: -pivot.x, y: -pivot.y)
    }

    private static func applyBody(_ c: CGContext, _ p: Pose) {
        c.translateBy(x: p.bodyDX, y: p.bodyDY)
        c.translateBy(x: G.bodyPivot.x, y: G.bodyPivot.y)
        c.rotate(by: rad(p.bodyRot))
        c.scaleBy(x: 1, y: p.bodySY)
        c.translateBy(x: -G.bodyPivot.x, y: -G.bodyPivot.y)
    }

    static func drawMascot(_ c: CGContext, _ p: Pose, prop: ((CGContext) -> Void)? = nil,
                           bodyProp: ((CGContext) -> Void)? = nil) {
        c.saveGState()
        c.translateBy(x: p.gx, y: p.gy)

        // Legs pivot at the feet and are clipped at the ground so stretching never pokes through.
        c.saveGState()
        c.clip(to: CGRect(x: -60, y: -80, width: 300, height: 80 + G.ground))
        c.setFillColor(C.clay)
        for i in 0..<4 {
            c.saveGState()
            if p.legHipPivot {
                c.translateBy(x: G.legX[i] + G.legW / 2, y: G.hip + p.bodyDY)
                c.rotate(by: rad(p.legRot[i]))
                let len = G.ground - G.hip - p.legLift[i]
                c.fill(CGRect(x: -G.legW / 2, y: -6, width: G.legW, height: len + 6))
                c.restoreGState()
                continue
            }
            c.translateBy(x: G.legX[i] + G.legW / 2, y: G.ground)
            c.rotate(by: rad(p.legRot[i]))
            c.scaleBy(x: 1, y: p.legSY[i])
            let full = G.ground - G.hip + 6
            if p.legUpperDX != 0 {
                let foot: CGFloat = 9
                c.fill(CGRect(x: -G.legW / 2, y: -foot, width: G.legW, height: foot))
                c.fill(CGRect(x: -G.legW / 2 + p.legUpperDX, y: -full, width: G.legW, height: full - foot + 0.5))
            } else {
                c.fill(CGRect(x: -G.legW / 2, y: -full, width: G.legW, height: full - p.legLift[i]))
            }
            c.restoreGState()
        }
        c.restoreGState()

        c.saveGState()
        applyBody(c, p)
        c.setFillColor(C.clay)
        var arms = [(p.lArm, G.lArm, G.lPivot)]
        if !p.rArmHidden {
            var r = G.rArm; r.size.width += p.rArmReach
            arms.append((p.rArm, r, G.rPivot))
        }
        for (arm, rect, pivot) in arms {
            c.saveGState(); applyArm(c, arm, pivot: pivot); c.fill(rect); c.restoreGState()
        }
        c.fill(G.body)
        drawEyes(c, p)
        bodyProp?(c)
        if let prop {
            c.saveGState(); applyArm(c, p.rArm, pivot: G.rPivot); prop(c); c.restoreGState()
        }
        c.restoreGState()
        c.restoreGState()
    }

    private static func drawEyes(_ c: CGContext, _ p: Pose) {
        c.setFillColor(C.eye)
        c.setStrokeColor(C.eye)
        for ex in G.eyeX {
            let x = ex + p.eyeDX, y = G.eyeY + p.eyeDY
            switch p.eyes {
            case .normal:
                let h = G.eyeSize * p.blink
                c.fill(CGRect(x: x, y: y + (G.eyeSize - h) / 2, width: G.eyeSize, height: h))
            case .focused:
                c.fill(CGRect(x: x, y: y + 3, width: G.eyeSize, height: 6))
            case .happy:
                // Pixel ^ made of 6-unit blocks: a bar with a block under each end.
                // Nudged slightly towards the middle of the face.
                // Centred 22 units either side of the middle of the face.
                let cx = (ex < G.body.midX ? G.body.midX - 24 : G.body.midX + 24) + p.eyeDX
                let topGap: CGFloat = 8.5
                let hy = G.body.minY + topGap + p.eyeDY
                c.fill(CGRect(x: cx - 6, y: hy, width: 12, height: 6))
                c.fill(CGRect(x: cx - 12, y: hy + 6, width: 6, height: 6))
                c.fill(CGRect(x: cx + 6, y: hy + 6, width: 6, height: 6))
            }
        }
    }

    // MARK: Props (drawn in right-arm space; hand is around x 98...116, y 26...42)

    private static func drawHammer(_ c: CGContext) {
        // Drawn for the long (reaching) arm: the hand end is at x 107...118.
        c.setFillColor(C.wood)
        c.fill(CGRect(x: 110, y: 4, width: 5, height: 30))
        c.setFillColor(C.steel)
        c.fill(CGRect(x: 101, y: -4, width: 23, height: 11))
        c.setFillColor(C.steelDark)
        c.fill(CGRect(x: 119, y: -4, width: 5, height: 11))
        // The whole arm is drawn again on top, from inside the body to the hand, so it stays
        // joined to the body however far it swings (no gap at the shoulder).
        c.setFillColor(C.clay)
        c.fill(CGRect(x: G.rArm.minX, y: G.rArm.minY, width: G.rArm.width + 11, height: G.rArm.height))
    }

    /// Drawn in body space: raised hand on the body's top-right corner, a vertical pole, and
    /// the flag as 5-unit checker cells (white and grey, since the Touch Bar is black).
    private static func drawFlag(_ c: CGContext, _ tf: Double) {
        let k = flagKey(tf)
        let g: CGFloat = 6.5                     // big flag cells, fewer of them
        // Hand sticks out of the body's right side at arm height, gripping the pole.
        let handTop: CGFloat = G.rArm.minY
        let hx = G.rArm.minX + k.hand
        c.setFillColor(C.clay)
        c.fill(CGRect(x: hx, y: handTop, width: G.rArm.width, height: G.rArm.height))

        // When the flag whips up-left, the top of the pole kicks one cell out to the right of
        // the part in the hand, leaving a step in the pole (as in the reference).
        let poleX = hx + 15
        let topShift: CGFloat = k.shape == .leftHigh ? g : 0
        let poleTopY: CGFloat = handTop - 7 * g
        for (col, row) in flagCells(k.shape) {
            c.setFillColor((row + col) % 2 == 0 ? C.paper : C.flagDark)
            c.fill(CGRect(x: poleX + topShift + CGFloat(col) * g, y: poleTopY + CGFloat(row) * g,
                          width: g, height: g))
        }
        c.setFillColor(rgb(0xFFFFFF))   // white pole
        var y = poleTopY
        while y < handTop {
            let lower = y >= handTop - 3 * g
            c.fill(CGRect(x: lower ? poleX : poleX + topShift, y: y, width: g, height: g + 0.3))
            y += g
        }
    }

    // MARK: World effects

    private static func drawWall(_ c: CGContext, _ t: Double) {
        // A brick lands every second hammer strike; the wall resets after 16 bricks.
        let strikes = t < hammerImpact ? 0 : Int((t - hammerImpact) / hammerPeriod) + 1
        let n = (strikes / 2) % 17
        for i in 0..<n {
            let row = i / 4, col = i % 4
            var y = G.ground - CGFloat(row + 1) * 8 + 1
            let x = 135 + CGFloat(col) * 13 + (row % 2 == 1 ? 6 : 0)
            var color = C.brick
            if i == n - 1 {
                let landed = hammerImpact + Double(2 * n - 1) * hammerPeriod
                let k = clamp01((t - landed) / 0.16)
                y -= CGFloat(14 * (1 - k) * (1 - k))
                if t - landed < 0.5 { color = C.brickNew }
            }
            c.setFillColor(color)
            c.fill(CGRect(x: x, y: y, width: 12, height: 7))
        }
    }

    private static func drawSparks(_ c: CGContext, _ t: Double) {
        guard t >= hammerImpact else { return }
        let k = Int((t - hammerImpact) / hammerPeriod)
        let age = t - (hammerImpact + Double(k) * hammerPeriod)
        guard age < 0.26 else { return }
        var rng = LCG(k)
        for i in 0..<6 {
            let ang = -Double.pi * (0.15 + 0.7 * rng.next())
            let v = 90 + 80 * rng.next()
            let x = 133 + cos(ang) * v * age
            let y = 52 + sin(ang) * v * age + 260 * age * age
            c.setFillColor(i % 2 == 0 ? C.gold : C.paper)
            let sz: CGFloat = age < 0.15 ? 4 : 3
            c.fill(CGRect(x: (x / 2).rounded() * 2, y: (y / 2).rounded() * 2, width: sz, height: sz))
        }
    }

    // MARK: Celebration (sprite frames measured from the reference clip)

    /// One stomp frame. Drawn on the reference's pixel grid: P = one leg width, x in pixels
    /// from the body's left edge, y in pixels up from the ground. Frames: 0 squat, 1-3 reach
    /// up-right (the tilt is drawn as half-pixel steps, not a rotation), 4 squat, 5-7 mirrored.
    private static func drawStompSprite(_ c: CGContext, _ frame: Int) {
        let P: CGFloat = G.legW
        let mirrored = frame >= 5
        let f = frame >= 4 ? frame - 4 : frame
        func px(_ x: CGFloat) -> CGFloat { mirrored ? 8 - x : x }
        // Pieces are collected and filled as one shape, so touching columns have no seams.
        var rects: [CGRect] = []
        func cell(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) {
            let a = px(x0), b = px(x1)
            rects.append(CGRect(x: G.body.minX + min(a, b) * P, y: G.ground - y1 * P,
                                width: abs(b - a) * P, height: (y1 - y0) * P))
        }
        var eyes: [(CGFloat, CGFloat)] = []
        if f == 0 {
            // Squat: low body, both hands straight out as full squares, stubby legs.
            for lx in [0, 2, 5, 7] as [CGFloat] { cell(lx, 0, lx + 1, 1.5) }
            cell(0, 1, 8, 6.75)
            cell(-2, 1.75, 0, 3.75)
            cell(8, 1.75, 10, 3.75)
            eyes = [(0.9, 3.75), (5.9, 3.75)]
        } else {
            let reachHigh = f == 2
            let lift: CGFloat = f == 3 ? 0.3 : (f == 2 ? 0.3 : 0)   // stomp: far legs leave the ground
            let drop: CGFloat = reachHigh ? -0.25 : 0
            // Legs: near pair planted, far pair (under the raised hand) a little shorter.
            cell(0, 0, 1, 2.6); cell(2, 0, 3, 2.6)
            cell(5, lift, 6, 3.1); cell(7, lift, 8, 3.1)
            // Body columns step up towards the raised hand.
            cell(0, 2.33 + drop, 2, 8.5 + drop)
            cell(2, 2.33 + drop, 4, 9.0 + drop)
            cell(4, 2.8 + drop, 8, 9.5 + drop)
            // Raised hand: a tall block on the top corner; angled further out when reaching high.
            if reachHigh {
                cell(7.5, 8.2, 8, 9.6)
                cell(7.9, 8.25, 9.5, 10.45)
                cell(8, 7.9, 9.0, 8.3)
                cell(8, 7.6, 8.5, 7.95)
            } else {
                cell(7.75, 7.5, 9.75, 10.4)
            }
            // Other hand sticks straight out (lower on the high reach).
            if reachHigh { cell(-2, 2.9, 0, 4.9) } else { cell(-2, 4.25, 0, 6.3) }
            eyes = [(0.9, 6.45 + drop), (6.0, 7.5 + drop)]
        }
        c.setFillColor(C.clay)
        c.beginPath(); c.addRects(rects); c.fillPath()
        rects.removeAll()
        for (ex, ey) in eyes { cell(ex, ey, ex + 1, ey + 1) }
        c.setFillColor(C.eye)
        c.beginPath(); c.addRects(rects); c.fillPath()
    }

    /// Confetti burst sprite, transcribed from the reference's 8 frames. Each frame is a fixed
    /// scatter of 12 px squares (pairs make the bars and diagonals) in a 235 px cell: a tight
    /// cluster that spreads, drifts down and thins out to one dot. The whole cell moves through
    /// the air with the article's particleYOffsets. 0 = orange, 1 = pink, 2 = blue.
    private static let burstY: [CGFloat] = [-65, -72, -76, -70, -58, -42, -22, 0]
    private static let burstFrames: [[(CGFloat, CGFloat, Int)]] = [
        [(43, 39, 0), (55, 39, 0), (103, 44, 1), (91, 56, 1), (18, 72, 2), (18, 84, 2),
         (56, 72, 1), (56, 84, 1), (103, 86, 0), (91, 98, 0), (30, 109, 2), (42, 121, 2),
         (113, 119, 2), (101, 131, 2)],
        [(67, 20, 0), (79, 20, 0), (135, 20, 1), (147, 20, 1), (67, 46, 1), (79, 58, 1),
         (19, 51, 2), (31, 63, 2), (114, 85, 0), (126, 85, 0), (54, 109, 2), (66, 109, 2),
         (149, 121, 2), (161, 133, 2)],
        [(81, 21, 0), (69, 33, 0), (149, 32, 1), (161, 44, 1), (69, 65, 1), (81, 65, 1),
         (12, 78, 2), (24, 78, 2), (116, 86, 0), (128, 98, 0), (55, 109, 2), (43, 121, 2),
         (163, 127, 2), (163, 139, 2)],
        [(73, 26, 0), (73, 38, 0), (204, 34, 1), (204, 46, 1), (67, 66, 1), (55, 78, 1),
         (17, 92, 2), (140, 92, 0), (152, 92, 0), (37, 119, 2), (37, 131, 2),
         (198, 136, 2), (186, 148, 2)],
        [(70, 56, 0), (82, 68, 0), (204, 88, 1), (70, 109, 1), (17, 120, 2), (157, 127, 0),
         (32, 154, 2), (198, 172, 2), (186, 184, 2)],
        [(59, 99, 0), (189, 127, 1), (17, 193, 2), (177, 222, 2)],
        [(17, 149, 0), (147, 176, 1)],
        [(17, 203, 1)],
    ]
    static var confettiColors: [CGColor] = [rgb(0xD97757), rgb(0xC46686), rgb(0x6A9BCC)]

    private static func drawConfetti(_ c: CGContext, _ t: Double) {
        // Burst 1 fires one frame in, when the right hand is up; burst 2 (mirrored, from the
        // left) fires six frames in, at the opposite stomp. Each repeats every 8 frames.
        let cycle = 8 * stompFrame
        let k: CGFloat = 0.42                      // reference px -> mascot units (square ~ half a leg)
        let cellW = 235 * k
        let sq = 12 * k
        for (delay, mirrored) in [(stompFrame, false), (6 * stompFrame, true)] {
            guard t >= delay else { continue }
            let n = floor((t - delay) / cycle)
            let start = delay + n * cycle
            guard start < celebrateDuration else { continue }
            let frame = Int((t - start) / stompFrame)
            guard frame < 8 else { continue }
            let cellX = mirrored ? G.body.midX + 15 - cellW : G.body.midX - 15
            let cellY: CGFloat = -40 + burstY[frame] * 0.6
            for (x, y, col) in burstFrames[frame] {
                let lx = mirrored ? cellW - x * k - sq : x * k      // scale(-1, 1) for burst 2
                c.setFillColor(confettiColors[col])
                c.fill(CGRect(x: cellX + lx, y: cellY + y * k, width: sq, height: sq))
            }
        }
    }

    /// Pixel "?" in the mascot's orange, synced to the shrug: it pops up and tips over as the
    /// hands go up, wobbles while the shrug is held, and lands with a little bounce.
    private static let questionGlyph = [
        ".###.",
        "#...#",
        "....#",
        "..##.",
        "..#..",
        ".....",
        "..#..",
    ]
    private static func drawBubble(_ c: CGContext, _ t: Double) {
        let u = fmod(t, 1.6)
        var hop = 0.0, tilt = 0.0
        if u < 0.16 { hop = sin(u / 0.16 * .pi / 2) }                                  // pop up
        else if u < 0.55 { hop = 1; tilt = 12 * sin((u - 0.16) / 0.39 * 2 * .pi) }    // wobble
        else if u < 0.7 { hop = 1 - power3In(seg(u, 0.55, 0.7)) * 1.25 }               // drop
        else if u < 0.86 { hop = lerp(-0.25, 0, power2Out(seg(u, 0.7, 0.86))) }       // bounce
        let px: CGFloat = 4
        let w = px * 5, h = px * 7
        let origin = CGPoint(x: 114, y: -12 - CGFloat(hop) * 5)
        c.saveGState()
        c.translateBy(x: origin.x + w / 2, y: origin.y + h)          // tip from the bottom dot
        c.rotate(by: rad(CGFloat(tilt)))
        c.translateBy(x: -w / 2, y: -h)
        c.setFillColor(C.clay)
        var rects: [CGRect] = []
        for (r, row) in questionGlyph.enumerated() {
            for (col, ch) in row.enumerated() where ch == "#" {
                rects.append(CGRect(x: CGFloat(col) * px, y: CGFloat(r) * px, width: px, height: px))
            }
        }
        c.beginPath(); c.addRects(rects); c.fillPath()
        c.restoreGState()
    }

    // MARK: Text

    static var workingTitleWidth: CGFloat = 82

    /// Where the status text starts in the full bar; the mascot keeps to the left of it.
    static func textX(_ bounds: CGRect) -> CGFloat {
        let s0 = bounds.height / G.viewUnits
        return bounds.minX + 8 + 22 * s0 + 206 * s0 + 10
    }

    private static let titleFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    private static let subFont = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static let subPara: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return p
    }()
    /// The text only changes a few times a second at most: lay it out once, not every frame.
    private static var textCache: (title: String, sub: String, t: NSAttributedString, tSize: CGSize,
                                   s: NSAttributedString, sSize: CGSize)?

    static func drawText(_ sc: Scene, x: CGFloat, maxX: CGFloat, bounds: CGRect) {
        if textCache?.title != sc.title || textCache?.sub != sc.subtitle {
            let title = NSAttributedString(string: sc.title, attributes: [.font: titleFont, .foregroundColor: NSColor.white])
            let sub = NSAttributedString(string: sc.subtitle, attributes: [
                .paragraphStyle: subPara, .font: subFont, .foregroundColor: NSColor(white: 1, alpha: 0.6),
            ])
            textCache = (sc.title, sc.subtitle, title, title.size(), sub, sub.size())
        }
        guard let tc = textCache else { return }
        let th = tc.tSize.height
        let y = bounds.midY - th / 2
        tc.t.draw(at: NSPoint(x: x, y: y))
        // While working, the subtitle sits after a fixed column (wide enough for the longest
        // spinner verb plus "..."), so it doesn't jump as the words and dots change.
        let titleCol = sc.mood == .working ? workingTitleWidth : tc.tSize.width
        let subX = x + titleCol + 10
        tc.s.draw(with: NSRect(x: subX, y: y + (th - tc.sSize.height) / 2 + 0.5, width: max(0, maxX - subX), height: tc.sSize.height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}


// MARK: - More scenes: one animation per activity, coffee, sweat, sleep, celebrations
//
// Same rules as above: everything is rectangles on the mascot's unit grid (body x 11...96,
// y 0...60, ground at 86), redrawn every frame from the time alone.

private enum C2 {
    static let blue = rgb(0x6A9BCC)
    static let blueDark = rgb(0x4F7FB0)
    static let green = rgb(0x8BD17C)
    static let greenDark = rgb(0x5FAE52)
    static let screen = rgb(0x15171A)
    static let yellow = rgb(0xF2C14E)
    static let pink = rgb(0xE8899B)
    static let lead = rgb(0x3A3A3A)
    static let sweat = rgb(0x9FD3F5)
    static let capBlue = rgb(0x3F57A8)
    static let mug = rgb(0xF4F1EA)
    static let coffee = rgb(0x6B4226)
    static let red = rgb(0xE4574F)
    static let flame = rgb(0xF59E3A)
}

private func celebrationPalette(_ k: Celebration) -> [CGColor] {
    switch k {
    case .normal: return [rgb(0xD97757), rgb(0xC46686), rgb(0x6A9BCC)]
    case .commit: return [rgb(0xF2C14E), rgb(0xD97757), rgb(0xF4F1EA)]
    case .push:   return [rgb(0x6A9BCC), rgb(0xF59E3A), rgb(0xF4F1EA)]
    case .tests:  return [rgb(0x8BD17C), rgb(0x5FAE52), rgb(0xF4F1EA)]
    }
}

/// Pixel glyphs: "#" = filled cell.
private func glyph(_ c: CGContext, _ rows: [String], x: CGFloat, y: CGFloat, px: CGFloat, color: CGColor) {
    var rects: [CGRect] = []
    for (r, row) in rows.enumerated() {
        for (col, ch) in row.enumerated() where ch == "#" {
            rects.append(CGRect(x: x + CGFloat(col) * px, y: y + CGFloat(r) * px, width: px + 0.2, height: px + 0.2))
        }
    }
    c.setFillColor(color)
    c.beginPath(); c.addRects(rects); c.fillPath()
}

// MARK: Poses

private func readPose(_ t: Double) -> Pose {
    var p = Pose()
    breathe(&p, t)
    // Eyes run along a line, then snap back to the start of the next one.
    let u = fmod(t, 1.4)
    p.eyeDX = u < 1.15 ? CGFloat(lerp(-4, 4, u / 1.15)) : CGFloat(lerp(4, -4, power2Out(seg(u, 1.15, 1.4))))
    p.eyeDY = 4
    if fmod(t, 4.3) > 4.18 { p.blink = 0.15 }
    p.lArm.dx = 11; p.rArmHidden = true          // the hands are drawn on the book instead
    p.bodyRot = CGFloat(sin(t * 2 * .pi / 5.6)) * 1.2
    return p
}

private func writePose(_ t: Double) -> Pose {
    var p = Pose()
    breathe(&p, t)
    blink(&p, t)
    p.eyeDX = 4; p.eyeDY = 1
    p.rArmHidden = true                          // drawn as a stretchy arm out to the pencil
    p.bodyRot = 2; p.bodyDX = 2
    for i in 0..<4 { p.legRot[i] = 1.5 }
    return p
}

private func typePose(_ t: Double) -> Pose {
    var p = Pose()
    let k = t * 2 * .pi * 3.2                    // quick alternating key presses
    p.rArm.dy = CGFloat(max(0, sin(k))) * 4
    p.lArm.dy = CGFloat(max(0, sin(k + .pi))) * 4
    p.rArmReach = 11
    p.bodyRot = 2.5; p.bodyDX = 2
    p.bodyDY = CGFloat(abs(sin(k))) * 0.8
    p.eyeDX = 4; p.eyeDY = 2
    blink(&p, t)
    for i in 0..<4 { p.legRot[i] = 2 }
    return p
}

private func globePose(_ t: Double) -> Pose {
    var p = Pose()
    breathe(&p, t)
    blink(&p, t)
    // A flick of the hand every 1.8 s keeps the globe spinning.
    let u = fmod(t, 1.8)
    p.rArmReach = 11
    p.rArm.rot = u < 0.18 ? CGFloat(-40 * sineOut(u / 0.18)) : CGFloat(-40 * (1 - power2InOut(seg(u, 0.18, 0.6))))
    p.eyeDX = 4; p.eyeDY = CGFloat(-1 + sin(t * 1.7))
    return p
}

private func searchPose(_ t: Double) -> Pose {
    var p = Pose()
    breathe(&p, t)
    let sweep = sin(t * 2 * .pi / 2.2)
    p.rArm.rot = CGFloat(18 + 26 * sweep)        // magnifier sweeps over the ground
    p.rArmReach = 11
    p.eyeDX = 4; p.eyeDY = CGFloat(3 + 2 * sweep)
    p.bodyRot = CGFloat(3 + 2 * sweep); p.bodyDX = 2
    for i in 0..<4 { p.legRot[i] = p.bodyRot * 0.7 }
    if fmod(t, 3.1) > 3.0 { p.blink = 0.15 }
    return p
}

private func directPose(_ t: Double) -> Pose {
    var p = Pose()
    breathe(&p, t)
    blink(&p, t)
    // Points the helpers on their way: arm up, small bounce on every send-off.
    let u = fmod(t, 1.1)
    p.rArmReach = 11
    p.rArm.rot = CGFloat(-55 + 12 * sin(u / 1.1 * 2 * .pi))
    p.gy = u < 0.2 ? CGFloat(-3 * sin(u / 0.2 * .pi)) : 0
    p.eyeDX = 4; p.eyeDY = -1
    return p
}

private func thinkPose(_ t: Double) -> Pose {
    var p = Pose()
    breathe(&p, t)
    p.eyeDX = 3; p.eyeDY = -3
    let look = fmod(t, 5.0)
    if look > 2.4 && look < 3.6 { p.eyeDX = -2 }              // glance the other way, mid-thought
    if fmod(t, 4.1) > 3.98 { p.blink = 0.15 }
    p.bodyRot = CGFloat(sin(t * 2 * .pi / 3.4)) * 2
    return p
}

private func coffeePose(_ t: Double, sip: Double) -> Pose {
    var p = Pose()
    breathe(&p, t)
    p.eyes = sip > 0.35 && sip < 0.75 ? .happy : .normal
    p.lArm.dx = 11                                              // hand drawn holding the mug
    p.bodyRot = CGFloat(-3 * sin(sip * .pi))
    p.eyeDX = -2
    return p
}

private func sleepPose(_ t: Double) -> Pose {
    var p = Pose()
    let b = sin(t * 2 * .pi / 4.2)
    p.legHipPivot = true
    let low: CGFloat = 10
    p.bodyDY = low + CGFloat(b) * 0.8
    p.bodySY = 1 + 0.025 * CGFloat(b)
    for i in 0..<4 { p.legLift[i] = low }
    p.blink = 0.12
    p.eyeDY = 3
    p.lArm.dy = 6; p.rArm.dy = 6
    return p
}

/// Little walking helper for the agent scene.
private func miniPose(_ t: Double) -> Pose {
    var p = Pose()
    let phase = t / 0.22 * 2 * .pi
    p.legHipPivot = true
    for i in 0..<4 { p.legLift[i] = sin(phase + (i % 2 == 0 ? 0 : .pi)) > 0.15 ? 9 : 2 }
    p.bodyDY = 2 + CGFloat(abs(sin(phase))) * 2
    p.eyeDX = 4
    return p
}

extension Renderer {

    // MARK: Working: pick the scene for the activity, with coffee breaks and tiredness

    static func drawWork(_ c: CGContext, _ sc: Scene, compact: Bool) {
        let tired = sc.workSecs > 30 * 60
        let t = tired ? sc.t * 0.8 : sc.t                            // a tired mascot works slower
        // After 10 minutes: a coffee break of 4 s every 22 s.
        if sc.workSecs > 10 * 60 {
            let u = fmod(sc.t, 22)
            if u > 17.5 {
                let sip = (u - 17.5) / 4.5
                var p = coffeePose(sc.t, sip: sip)
                if tired { p.blink = min(p.blink, 0.5) }
                drawMascot(c, p, bodyProp: { c in drawMug(c, sip, sc.t); if sc.heavy { drawSweat(c, sc.t) } })
                return
            }
        }
        let sweat: ((CGContext) -> Void)? = sc.heavy ? { c in drawSweat(c, t) } : nil
        func tiredEyes(_ p: inout Pose) {
            guard tired else { return }
            if p.eyes == .normal { p.blink = min(p.blink, 0.45) }
            p.bodyDY += 2
        }
        switch sc.activity {
        case .build:
            if !compact { drawWall(c, t) }
            var p = workingPose(t); tiredEyes(&p)
            drawMascot(c, p, prop: drawHammer, bodyProp: sweat)
            drawSparks(c, t)
        case .read:
            var p = readPose(t); tiredEyes(&p)
            drawMascot(c, p, bodyProp: { c in drawBook(c, t); sweat?(c) })
        case .write:
            if !compact { drawEasel(c, t) }
            var p = writePose(t); tiredEyes(&p)
            drawMascot(c, p, bodyProp: sweat)
            drawPencilArm(c, t, p)
        case .command:
            if !compact { drawLaptop(c, t) }
            var p = typePose(t); tiredEyes(&p)
            drawMascot(c, p, bodyProp: sweat)
        case .web:
            if !compact { drawGlobe(c, t) }
            var p = globePose(t); tiredEyes(&p)
            drawMascot(c, p, bodyProp: sweat)
        case .search:
            if !compact { drawCodeGround(c, t) }
            var p = searchPose(t); tiredEyes(&p)
            drawMascot(c, p, prop: drawMagnifier, bodyProp: sweat)
        case .agent:
            if !compact { drawMinis(c, t) }
            var p = directPose(t); tiredEyes(&p)
            drawMascot(c, p, bodyProp: sweat)
        case .think:
            var p = thinkPose(t); tiredEyes(&p)
            drawMascot(c, p, bodyProp: sweat)
            drawThought(c, t)
        }
    }

    // MARK: Read: an open book held in front, pages turning

    static func drawBook(_ c: CGContext, _ t: Double) {
        let top: CGFloat = 31, bottom: CGFloat = 55
        c.setFillColor(C2.blueDark)                                     // cover
        c.fill(CGRect(x: 20, y: top - 1, width: 68, height: bottom - top + 3))
        c.setFillColor(C.paper)
        c.fill(CGRect(x: 23, y: top, width: 30, height: bottom - top))  // left page
        c.fill(CGRect(x: 55, y: top, width: 30, height: bottom - top))  // right page
        c.setFillColor(CGColor(gray: 0.55, alpha: 1))
        c.fill(CGRect(x: 53, y: top, width: 2, height: bottom - top))   // spine
        // Text lines: the right page fills in as the eyes read along.
        let read = fmod(t, 1.4 * 5) / 1.4
        c.setFillColor(CGColor(gray: 0.62, alpha: 1))
        let widths: [CGFloat] = [22, 18, 24, 15, 20]
        for i in 0..<5 {
            let y = top + 4 + CGFloat(i) * 4
            c.fill(CGRect(x: 26, y: y, width: widths[(i + 2) % 5], height: 1.6))
            let shade: CGFloat = Double(i) < read ? 0.38 : 0.62          // lines already read darken
            c.setFillColor(CGColor(gray: shade, alpha: 1))
            c.fill(CGRect(x: 58, y: y, width: widths[i], height: 1.6))
            c.setFillColor(CGColor(gray: 0.62, alpha: 1))
        }
        // Page turn every 7 s: a page swings from the right page over to the left.
        let f = fmod(t, 7.0)
        if f > 6.55 {
            let k = power2InOut((f - 6.55) / 0.45)
            let w = CGFloat(abs(cos(k * .pi))) * 30
            let x = k < 0.5 ? 55 : 53 - w
            c.setFillColor(k < 0.5 ? C.paper : CGColor(gray: 0.86, alpha: 1))
            c.fill(CGRect(x: x, y: top - 2 * CGFloat(sin(k * .pi)), width: max(1, w), height: bottom - top))
        }
        // Hands on the book's edges.
        c.setFillColor(C.clay)
        c.fill(CGRect(x: 10, y: 38, width: 14, height: 14))
        c.fill(CGRect(x: 84, y: 38, width: 14, height: 14))
    }

    // MARK: Write: a sheet on an easel, lines written one by one

    private static let easel = (x: CGFloat(124), y: CGFloat(14), w: CGFloat(50), h: CGFloat(44))
    private static let lineCount = 5, lineTime = 1.15

    private static func pencilTip(_ t: Double) -> (CGPoint, Int, Double) {
        let cycle = Double(lineCount) * lineTime + 0.8
        let u = fmod(t, cycle)
        let line = min(lineCount - 1, Int(u / lineTime))
        let prog = u >= Double(lineCount) * lineTime ? 1 : fmod(u, lineTime) / lineTime
        let x = easel.x + 8 + CGFloat(prog) * (easel.w - 16)
        let y = easel.y + 9 + CGFloat(line) * 7 + CGFloat(sin(t * 38)) * 1.2
        return (CGPoint(x: x, y: y), line, prog)
    }

    static func drawEasel(_ c: CGContext, _ t: Double) {
        let e = easel
        c.setFillColor(C.wood)                                     // legs to the ground
        c.fill(CGRect(x: e.x + 6, y: e.y + e.h, width: 4, height: G.ground - e.y - e.h))
        c.fill(CGRect(x: e.x + e.w - 10, y: e.y + e.h, width: 4, height: G.ground - e.y - e.h))
        c.fill(CGRect(x: e.x - 2, y: e.y - 2, width: e.w + 4, height: e.h + 4))
        let cycle = Double(lineCount) * lineTime + 0.8
        let u = fmod(t, cycle)
        // Finished sheet slides down and away; a fresh one is already underneath.
        let slide = u > Double(lineCount) * lineTime + 0.3 ? power2InOut(seg(u, Double(lineCount) * lineTime + 0.3, cycle)) : 0
        c.saveGState()
        c.clip(to: CGRect(x: e.x, y: e.y, width: e.w, height: e.h))
        c.setFillColor(C.paper)
        c.fill(CGRect(x: e.x, y: e.y, width: e.w, height: e.h))
        c.translateBy(x: 0, y: CGFloat(slide) * e.h)
        c.setFillColor(C.paper)
        c.fill(CGRect(x: e.x, y: e.y, width: e.w, height: e.h))
        let (_, line, prog) = pencilTip(t)
        c.setFillColor(C2.lead)
        for i in 0..<lineCount {
            let full = i < line || (u >= Double(lineCount) * lineTime)
            let w = (e.w - 16) * (full ? 1 : (i == line ? CGFloat(prog) : 0))
            guard w > 0 else { continue }
            // Handwriting: short dashes with small gaps.
            var x: CGFloat = 0
            var k = LCG(i * 7 + 3)
            while x < w {
                let dash = CGFloat(4 + 6 * k.next())
                c.fill(CGRect(x: e.x + 8 + x, y: e.y + 8 + CGFloat(i) * 7, width: min(dash, w - x), height: 1.8))
                x += dash + 2.5
            }
        }
        c.restoreGState()
        c.setFillColor(C.gold)                                     // clip at the top
        c.fill(CGRect(x: e.x + e.w / 2 - 7, y: e.y - 5, width: 14, height: 6))
    }

    /// Right arm stretched out from the body to the pencil on the easel.
    static func drawPencilArm(_ c: CGContext, _ t: Double, _ p: Pose) {
        let (tip, _, _) = pencilTip(t)
        let handX = tip.x - 21, handY = tip.y - 6
        c.saveGState()
        c.translateBy(x: p.gx + p.bodyDX, y: p.gy + p.bodyDY)
        c.setFillColor(C.clay)
        let armY = min(max(handY, 18), 44)
        c.fill(CGRect(x: 90, y: armY + 1, width: handX - 88, height: 10))     // arm
        c.fill(CGRect(x: handX, y: handY, width: 12, height: 12))            // hand
        c.restoreGState()
        // Pencil (world space so the tip stays on the line).
        c.setFillColor(C2.pink); c.fill(CGRect(x: tip.x - 25, y: tip.y - 3, width: 4, height: 5))
        c.setFillColor(C2.yellow); c.fill(CGRect(x: tip.x - 21, y: tip.y - 3, width: 14, height: 5))
        c.setFillColor(rgb(0xE9C9A0)); c.fill(CGRect(x: tip.x - 7, y: tip.y - 2.5, width: 4, height: 4))
        c.setFillColor(C2.lead); c.fill(CGRect(x: tip.x - 3, y: tip.y - 1.5, width: 3, height: 2.5))
        // Hand drawn again over the pencil so it grips it.
        c.saveGState()
        c.translateBy(x: p.gx + p.bodyDX, y: p.gy + p.bodyDY)
        c.setFillColor(C.clay)
        c.fill(CGRect(x: handX + 2, y: handY + 1, width: 9, height: 10))
        c.restoreGState()
    }

    // MARK: Command: a laptop, output scrolling on the screen

    static func drawLaptop(_ c: CGContext, _ t: Double) {
        let sx: CGFloat = 124, sy: CGFloat = 40, sw: CGFloat = 56, sh: CGFloat = 38
        c.setFillColor(C.steelDark)
        c.fill(CGRect(x: sx - 3, y: sy - 3, width: sw + 6, height: sh + 6))          // lid
        c.setFillColor(C2.screen)
        c.fill(CGRect(x: sx, y: sy, width: sw, height: sh))
        c.setFillColor(C.steel)
        c.fill(CGRect(x: sx - 10, y: G.ground - 5, width: sw + 20, height: 5))         // base
        c.setFillColor(C.steelDark)
        c.fill(CGRect(x: sx - 3, y: sy + sh + 3, width: sw + 6, height: G.ground - 5 - sy - sh - 3))   // hinge
        // One new line every 0.42 s; the screen holds 6 and scrolls.
        let step = 0.42
        let n = Int(t / step)
        let partial = fmod(t, step) / step
        let rows = 6
        c.saveGState()
        c.clip(to: CGRect(x: sx, y: sy, width: sw, height: sh))
        let first = max(0, n - rows + 1)
        for line in first...n {
            let row = line - first
            let y = sy + 4 + CGFloat(row) * 5.6
            var r = LCG(line * 31 + 7)
            let full = CGFloat(12 + (sw - 20) * r.next())
            let w = line == n ? full * CGFloat(min(1, partial * 1.6)) : full
            let isPrompt = line % 4 == 0
            if isPrompt {
                c.setFillColor(C.clay); c.fill(CGRect(x: sx + 3, y: y, width: 3, height: 2.6))
            }
            c.setFillColor(isPrompt ? C.paper : (r.next() > 0.8 ? C.gold : C2.green))
            c.fill(CGRect(x: sx + (isPrompt ? 8 : 3), y: y, width: w, height: 2.6))
            if line == n, fmod(t, 0.5) < 0.3 {                                         // blinking cursor
                c.setFillColor(C.paper)
                c.fill(CGRect(x: sx + (isPrompt ? 9 : 4) + w, y: y - 0.4, width: 3, height: 3.4))
            }
        }
        c.restoreGState()
    }

    // MARK: Web: a spinning globe on a stand

    static func drawGlobe(_ c: CGContext, _ t: Double) {
        let cx: CGFloat = 152, cy: CGFloat = 46, r: CGFloat = 22, px: CGFloat = 3.5
        c.setFillColor(C.wood)
        c.fill(CGRect(x: cx - 12, y: G.ground - 4, width: 24, height: 4))
        c.fill(CGRect(x: cx - 2, y: cy + r, width: 4, height: G.ground - 4 - cy - r))
        c.setFillColor(C.steel)                                               // meridian ring
        c.fill(CGRect(x: cx + r + 1, y: cy - 6, width: 3, height: 12))
        // A flick every 1.8 s speeds it up, then it slows down.
        let u = fmod(t, 1.8)
        let spin = Double(Int(t / 1.8)) * 1.6 + 1.6 * power2Out(min(1, u / 1.2))
        var y = -r
        while y < r {
            var x = -r
            while x < r {
                let dx = x + px / 2, dy = y + px / 2
                if dx * dx + dy * dy <= r * r {
                    let lat = asin(Double(dy / r))
                    let lon = asin(max(-1, min(1, Double(dx) / (Double(r) * max(0.2, cos(lat)))))) + spin
                    let land = sin(lon * 2.0) + cos(lat * 3.2 + lon) * 0.9 + sin(lon * 5 + lat * 2) * 0.35 > 0.75
                    let edge = (dx * dx + dy * dy) > (r - 4) * (r - 4) && dx > 0
                    c.setFillColor(land ? (edge ? C2.greenDark : C2.green) : (edge ? C2.blueDark : C2.blue))
                    c.fill(CGRect(x: cx + x, y: cy + y, width: px + 0.2, height: px + 0.2))
                }
                x += px
            }
            y += px
        }
        // Shine
        c.setFillColor(CGColor(gray: 1, alpha: 0.35))
        c.fill(CGRect(x: cx - r * 0.55, y: cy - r * 0.6, width: px * 2, height: px))
    }

    // MARK: Search: magnifier over a row of code blocks

    static func drawMagnifier(_ c: CGContext) {
        // Arm space: hand around x 107...118, y 22...44 (long arm).
        c.setFillColor(C.wood)
        c.fill(CGRect(x: 112, y: 30, width: 14, height: 5))                    // handle
        c.setFillColor(CGColor(srgbRed: 0.78, green: 0.9, blue: 1, alpha: 0.6))
        c.fill(CGRect(x: 129, y: 22, width: 16, height: 20))                   // glass
        c.setFillColor(C.steel)
        c.fill(CGRect(x: 126, y: 19, width: 22, height: 3))
        c.fill(CGRect(x: 126, y: 42, width: 22, height: 3))
        c.fill(CGRect(x: 126, y: 22, width: 3, height: 20))
        c.fill(CGRect(x: 145, y: 22, width: 3, height: 20))
        c.setFillColor(C.clay)
        c.fill(CGRect(x: G.rArm.minX, y: G.rArm.minY, width: G.rArm.width + 11, height: G.rArm.height))
    }

    static func drawCodeGround(_ c: CGContext, _ t: Double) {
        // Blocks of "code" on the ground; the one under the glass lights up.
        let sweep = (sin(t * 2 * .pi / 2.2) + 1) / 2
        let lensX = 128 + CGFloat(sweep) * 52
        var x: CGFloat = 118
        var k = LCG(11)
        while x < 205 {
            let w = CGFloat(5 + 9 * k.next())
            let hit = abs(x + w / 2 - lensX) < 9
            c.setFillColor(hit ? C.gold : CGColor(gray: 0.45, alpha: 1))
            c.fill(CGRect(x: x, y: G.ground - 4, width: w, height: 3))
            if k.next() > 0.5 {
                c.setFillColor(hit ? C.paper : CGColor(gray: 0.32, alpha: 1))
                c.fill(CGRect(x: x + 2, y: G.ground - 9, width: w * 0.7, height: 3))
            }
            x += w + 3
        }
    }

    // MARK: Agent: little helpers marching off to work

    static func drawMinis(_ c: CGContext, _ t: Double) {
        let period = 3.3, gap = 1.1
        for i in 0..<3 {
            let lt = t - Double(i) * gap
            guard lt >= 0 else { continue }
            let u = fmod(lt, period) / period
            let x = 112 + CGFloat(u) * 120
            c.saveGState()
            let s: CGFloat = 0.34
            c.translateBy(x: x, y: G.ground * (1 - s))
            c.scaleBy(x: s, y: s)
            var p = miniPose(lt)
            p.gy = u < 0.08 ? CGFloat(-20 * sin(u / 0.08 * .pi)) : 0       // hop out of the big one
            drawMascot(c, p)
            c.restoreGState()
        }
    }

    // MARK: Think: thought bubble with typing dots

    static func drawThought(_ c: CGContext, _ t: Double) {
        let u = fmod(t, 3.0)
        let dots: [(CGFloat, CGFloat, CGFloat, Double)] = [(100, 0, 3, 0.0), (106, -7, 4.5, 0.25), (114, -15, 6, 0.5)]
        c.setFillColor(C.paper)
        for (x, y, sz, at) in dots where u >= at {
            c.fill(CGRect(x: x, y: y, width: sz, height: sz))
        }
        guard u >= 0.75 else { return }
        // Cloud: a few overlapping blocks, then three dots that bounce in turn.
        let bx: CGFloat = 122, by: CGFloat = -19
        c.fill(CGRect(x: bx, y: by + 3, width: 36, height: 12))
        c.fill(CGRect(x: bx + 4, y: by, width: 28, height: 18))
        c.setFillColor(C.eye)
        for i in 0..<3 {
            let ph = t * 2 * .pi / 0.9 - Double(i) * 0.9
            let hop = CGFloat(max(0, sin(ph))) * 2.5
            c.fill(CGRect(x: bx + 8 + CGFloat(i) * 8, y: by + 7 - hop, width: 4, height: 4))
        }
    }

    // MARK: Coffee break

    static func drawMug(_ c: CGContext, _ sip: Double, _ t: Double) {
        // Raised to the face and tipped while drinking.
        let up = sip < 0.25 ? power2Out(sip / 0.25) : (sip > 0.8 ? 1 - power2InOut((sip - 0.8) / 0.2) : 1)
        let mx: CGFloat = 4, my: CGFloat = 40 - CGFloat(up) * 16
        c.saveGState()
        c.translateBy(x: mx + 8, y: my + 8)
        c.rotate(by: rad(CGFloat(-25 * (sip > 0.3 && sip < 0.75 ? 1 : 0)) * CGFloat(up)))
        c.translateBy(x: -8, y: -8)
        c.setFillColor(C2.mug)
        c.fill(CGRect(x: -2, y: -2, width: 18, height: 19))
        c.fill(CGRect(x: -8, y: 2, width: 6, height: 3)); c.fill(CGRect(x: -8, y: 10, width: 6, height: 3)); c.fill(CGRect(x: -8, y: 2, width: 3, height: 11))
        c.setFillColor(C2.coffee)
        c.fill(CGRect(x: 0, y: -0.5, width: 14, height: 3.5))
        c.setFillColor(C.clay)
        c.fill(CGRect(x: 10, y: 5, width: 14, height: 14))                         // hand
        c.restoreGState()
        // Steam
        c.setFillColor(CGColor(gray: 1, alpha: 0.55))
        for i in 0..<3 {
            let st = fmod(t * 1.3 + Double(i) * 0.33, 1)
            let sxx = mx + 3 + CGFloat(i) * 4 + CGFloat(sin(st * 6 + Double(i))) * 2
            c.fill(CGRect(x: sxx, y: my - 4 - CGFloat(st) * 14, width: 2.5, height: 2.5))
        }
    }

    // MARK: Sweat (context nearly full)

    static func drawSweat(_ c: CGContext, _ t: Double) {
        for (i, x) in [CGFloat(6), 99].enumerated() {
            let u = fmod(t + Double(i) * 0.7, 1.4) / 1.4
            let y = 4 + CGFloat(u * u) * 26
            let a = u < 0.75 ? 1.0 : 1 - (u - 0.75) / 0.25
            c.setFillColor(C2.sweat.copy(alpha: CGFloat(a)) ?? C2.sweat)
            c.fill(CGRect(x: x, y: y, width: 4, height: 4))
            c.fill(CGRect(x: x - 1.5, y: y + 4, width: 7, height: 5))
        }
    }

    // MARK: Night: cap and Zzz

    static func drawNightcap(_ c: CGContext) {
        c.setFillColor(C2.capBlue)
        c.fill(CGRect(x: 58, y: -7, width: 40, height: 7))
        c.fill(CGRect(x: 64, y: -13, width: 30, height: 6))
        c.fill(CGRect(x: 72, y: -18, width: 20, height: 5))
        c.fill(CGRect(x: 86, y: -21, width: 14, height: 4))
        c.fill(CGRect(x: 96, y: -18, width: 6, height: 8))                      // tip droops over
        c.setFillColor(C.paper)
        c.fill(CGRect(x: 55, y: -3, width: 46, height: 5))                       // trim
        c.fill(CGRect(x: 99, y: -12, width: 8, height: 8))                       // pom-pom
    }

    private static let zGlyph = ["####", "..#.", ".#..", "####"]
    static func drawZzz(_ c: CGContext, _ t: Double) {
        for i in 0..<3 {
            let u = fmod(t / 3.6 + Double(i) / 3, 1)
            let px: CGFloat = 1.6 + CGFloat(u) * 1.6
            let x = 108 + CGFloat(u) * 34 + CGFloat(sin(u * 9)) * 3
            let y = 6 - CGFloat(u) * 30
            let a = u < 0.15 ? u / 0.15 : (u > 0.7 ? (1 - u) / 0.3 : 1)
            glyph(c, zGlyph, x: x, y: y, px: px, color: C.paper.copy(alpha: CGFloat(a)) ?? C.paper)
        }
    }

    // MARK: Celebration extras: star for a commit, rocket for a push, check for passing tests

    private static let starGlyph = ["...#...", "..###..", "#######", ".#####.", "..###..", ".##.##.", "##...##"]
    private static let checkGlyph = ["......##", ".....##.", "##..##..", ".####...", "..##...."]
    private static let rocketGlyph = ["..#..", ".###.", ".#.#.", ".###.", ".###.", "#####", "#.#.#"]

    static func drawCelebrationProp(_ c: CGContext, _ k: Celebration, _ t: Double) {
        switch k {
        case .normal: return
        case .commit, .tests:
            let pop = t < 0.35 ? sineOut(t / 0.35) * 1.2 : 1.2 - 0.2 * power2Out(seg(t, 0.35, 0.6))
            let px = CGFloat(5.2 * pop)
            let rows = k == .commit ? starGlyph : checkGlyph
            let w = CGFloat(rows[0].count) * px, h = CGFloat(rows.count) * px
            let bob = CGFloat(sin(t * 5)) * 2
            let x = 128 - w / 2, y = -50 - h / 2 + bob
            if k == .commit {     // sparkle around the star
                c.setFillColor(C.paper)
                for i in 0..<4 {
                    let a = Double(i) * .pi / 2 + t * 2
                    c.fill(CGRect(x: 126 + CGFloat(cos(a)) * 30, y: -52 + CGFloat(sin(a)) * 24, width: 4, height: 4))
                }
            }
            glyph(c, rows, x: x, y: y, px: px, color: k == .commit ? C.gold : C2.green)
        case .push:
            let u = seg(t, 0.15, 2.6)
            let x: CGFloat = 132, y = 70 - CGFloat(power3In(u)) * 170
            let px: CGFloat = 6
            // Smoke puffs left behind
            c.setFillColor(CGColor(gray: 0.85, alpha: 0.7))
            for i in 0..<5 {
                let pu = u - Double(i) * 0.08
                guard pu > 0 else { continue }
                let py = 70 - CGFloat(power3In(pu)) * 170 + 30
                let sz = CGFloat(4 + i * 2)
                c.fill(CGRect(x: x + 10 - sz / 2 + CGFloat(i % 2 == 0 ? -3 : 3), y: py, width: sz, height: sz))
            }
            glyph(c, rocketGlyph, x: x, y: y, px: px, color: C.paper)
            c.setFillColor(C2.blue)
            c.fill(CGRect(x: x + 2 * px, y: y + 2 * px, width: px, height: px))        // window
            let flick = fmod(t, 0.12) < 0.06
            c.setFillColor(C2.flame)
            c.fill(CGRect(x: x + px, y: y + 7 * px, width: 3 * px, height: flick ? 2 * px : 1.3 * px))
            c.setFillColor(C.gold)
            c.fill(CGRect(x: x + 2 * px, y: y + 7 * px, width: px, height: flick ? 3 * px : 2 * px))
        }
    }
}
