import CoreMedia
import CoreVideo
import Foundation
import simd
import Testing
import TolehFakes
@testable import TolehCore
@testable import TolehMedia

/// Looks, light and motion blur: what happens to a picture on its way to the screen and into the finished video.
@Suite(.fewAtOnce) struct FinishTests {
    static func shot(_ colour: @escaping (Vec2) -> Vec3) -> Shot {
        let b = buffer(1024, 512)
        paint(b, colour)
        return Shot(source: Source(size: SIMD2(1024, 512)), frame: 0, time: 0, buffers: [b])
    }
    static let ahead = Aim(yaw: 0, pitch: 0, fov: 80)

    static func pixels(_ s: Shot, _ f: Finish?, _ aim: Aim = ahead, sweep: Sweep? = nil, width: Int = 160, height: Int = 160) throws -> Pixels {
        Pixels(try #require(Painter.shared.image(s, Look(.flat(aim, aspect: Double(width) / Double(height)), steady: .off, sweep: sweep, finish: f), width: width, height: height, fine: true)))
    }
    static func brightness(_ v: Vec3) -> Double { simd_dot(v, Vec3(0.2126, 0.7152, 0.0722)) }
    /// The average of all of it.
    static func mean(_ p: Pixels) -> Vec3 { (0..<p.h).reduce(Vec3.zero) { s, y in (0..<p.w).reduce(s) { $0 + p[$1, y] } } / Double(p.w * p.h) }

    @Test func withoutALookItIsTheFootageItself() throws {
        let s = PainterTests.around, light = Light(black: 0.1, white: 0.8, lift: 1, warmth: 0.5)
        #expect(try Self.pixels(s, nil).data == Self.pixels(s, Finish(light, .plain)).data)
        // The map of everything around you is for finding your way. It stays as it is.
        let maps = [nil, Finish(light, .vivid)].map { Pixels(Painter.shared.image(s, Look(.sphere, steady: .off, finish: $0), width: 200, height: 100)!).data }
        #expect(maps[0] == maps[1])
    }

    @Test(arguments: Mood.allCases) func greyStaysInOrder(_ mood: Mood) throws {
        for light in [Light(), Light(lift: 1.5), Light(black: 0.08, white: 0.7, lift: 0.5, colour: 0.6), Light(lift: -0.5)] {
            var before = -1.0
            for v in [0, 0.05, 0.1, 0.2, 0.3, 0.45, 0.6, 0.75, 0.9, 1] {
                // The corners of some looks are darker, so this is the middle.
                let c = try Self.pixels(Self.shot { _ in Vec3(v, v, v) }, Finish(light, mood))[80, 80], l = Self.brightness(c)
                #expect(l > before - 0.004, "\(mood) \(v): \(l) after \(before)")
                // What a look tints on purpose doesn't count.
                if mood == .plain || mood == .natural || mood == .vivid { #expect(c.max() - c.min() < 0.012, "\(mood) \(v): \(c)") }
                if v == 0 { #expect(l < 0.06) }
                if v == 1 { #expect(l > 0.93) }
                before = l
            }
        }
    }

    @Test func dimPicturesGetBrighterAndSkiesStay() throws {
        func shown(_ v: Double, _ lift: Double) throws -> Double { Self.brightness(try Self.pixels(Self.shot { _ in Vec3(v, v, v) }, Finish(Light(lift: lift), .natural))[80, 80]) }
        #expect(try shown(0.15, 1.2) > shown(0.15, 0) * 1.6)
        #expect(try shown(0.9, 1.2) - shown(0.9, 0) < 0.06)
        // Somebody dark in front of a bright sky: they get brighter, and the sky around them has no edge of light.
        let s = Self.shot { p in abs(p.x - 0.5) < 0.04 ? Vec3(0.12, 0.12, 0.12) : Vec3(0.8, 0.8, 0.8) }
        let plain = try Self.pixels(s, nil), better = try Self.pixels(s, Finish(Light(lift: 1.5), .natural)), row = (0..<160).map { Self.brightness(better[$0, 80]) }
        #expect(plain[80, 80].y < 0.13 && row[80] > 0.2)
        // From the edge outwards. One picture pixel or two are the edge itself.
        let edge = (80..<160).first { row[$0] > 0.6 }!, sky = Array(row[(edge + 2)...])
        #expect(sky.max()! - sky.min()! < 0.05, "\(sky.map { ($0 * 100).rounded() })")
    }

    @Test func coloursGetStrongerButSkinHardly() throws {
        func gain(_ c: Vec3) throws -> Double {
            let a = try Self.pixels(Self.shot { _ in c }, Finish(Light(), .natural))[80, 80], b = try Self.pixels(Self.shot { _ in c }, Finish(Light(colour: 0.8), .natural))[80, 80]
            #expect(abs(Self.brightness(a) - Self.brightness(b)) < 0.02)
            return (b.max() - b.min()) / (a.max() - a.min())
        }
        // The same strength of colour: a face, and a pale sky.
        let skin = try gain(Vec3(0.64, 0.48, 0.42)), sky = try gain(Vec3(0.42, 0.51, 0.64)), strong = try gain(Vec3(0.9, 0.05, 0.05))
        #expect(sky > 1.25 && skin < 1 + (sky - 1) * 0.55 && skin > 1 && strong < 1.1, "\(sky) \(skin) \(strong)")
        // All the way down is black and white, whatever the look.
        for mood in [Mood.natural, .vivid] { let none = try Self.pixels(Self.shot { _ in Vec3(0.2, 0.5, 0.8) }, Finish(Light(colour: -1), mood))[80, 80]; #expect(none.max() - none.min() < 0.02, "\(mood) \(none)") }
    }

    @Test func waterGivesRedBackOnlyToWhatIsDark() throws {
        let f = Finish(Light(rescue: 0.6), .natural), face = try Self.pixels(Self.shot { _ in Vec3(0.06, 0.13, 0.15) }, f)[80, 80], water = try Self.pixels(Self.shot { _ in Vec3(0.2, 0.75, 0.95) }, f)[80, 80]
        #expect(face.x > face.y && face.y >= face.z * 0.8 && water.z > water.y && water.y > water.x * 1.5, "\(face) \(water)")
    }

    @Test func everyLookIsAnother() throws {
        let all = try Mood.allCases.map { try Self.pixels(PainterTests.around, Finish(Light(), $0)) }
        for i in all.indices { for j in all.indices where i < j {
            let off = zip(all[i].data, all[j].data).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            #expect(Double(off) / Double(all[i].data.count) > 1.5, "\(Mood.allCases[i]) \(Mood.allCases[j])")
        } }
    }

    @Test func sharperWithoutHalos() throws {
        // An edge between two greys, soft because every pixel of footage is blown up to two.
        let s = Self.shot { p in let v = p.x < 0.5 ? 0.3 : 0.65; return Vec3(v, v, v) }
        func row(_ f: Finish?) throws -> [Double] { let p = try Self.pixels(s, f, Aim(yaw: 0, pitch: 0, fov: 60), width: 360, height: 360); return (0..<360).map { Self.brightness(p[$0, 180]) } }
        func steepest(_ r: [Double]) -> Double { zip(r, r.dropFirst()).map { $1 - $0 }.max()! / (r[359] - r[0]) }
        let soft = try row(nil), crisp = try row(Finish(Light(), .natural))
        #expect(steepest(crisp) > steepest(soft) * 1.12, "\(steepest(soft)) \(steepest(crisp))")
        // On both sides it goes a little too far, for a pixel or two. After that there is no trace of it.
        let edge = crisp.firstIndex { $0 > (crisp[0] + crisp[359]) / 2 }!, step = crisp[359] - crisp[0]
        #expect(crisp.max()! - crisp[359] < 0.15 * step && crisp[0] - crisp.min()! < 0.15 * step)
        #expect(crisp[..<(edge - 4)].allSatisfy { abs($0 - crisp[0]) < 0.012 } && crisp[(edge + 5)...].allSatisfy { abs($0 - crisp[359]) < 0.012 }, "\(crisp[(edge - 12)..<(edge + 12)].map { ($0 * 1000).rounded() })")
    }

    /// As in a real camera, what moves across the picture is smeared in that direction only.
    @Test func blursAlongTheMove() throws {
        let columns = Self.shot { p in let v = 0.5 + 0.4 * sin(p.x * 360 * 2 * .pi / 9); return Vec3(v, v, v) }   // 9 degrees each
        let rows = Self.shot { p in let v = 0.5 + 0.4 * sin(p.y * 180 * 2 * .pi / 9); return Vec3(v, v, v) }
        /// How strong the stripes are near the middle.
        func strength(_ s: Shot, _ sweep: Sweep?, _ aim: Aim = FinishTests.ahead) throws -> Double {
            let p = try Self.pixels(s, nil, aim, sweep: sweep, width: 200, height: 200), v = (70..<130).flatMap { y in (70..<130).map { p[$0, y].x } }, m = v.reduce(0, +) / Double(v.count)
            #expect(abs(m - 0.5) < 0.05)
            return (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count)).squareRoot()
        }
        let still = (try strength(columns, nil), try strength(rows, nil)), turn = Sweep(from: Aim(yaw: -4.5, pitch: 0, fov: 80), to: Aim(yaw: 4.5, pitch: 0, fov: 80)), tilt = Sweep(from: Aim(yaw: 0, pitch: -4.5, fov: 80), to: Aim(yaw: 0, pitch: 4.5, fov: 80))
        #expect(still.0 > 0.25 && still.1 > 0.25)
        #expect(try strength(columns, turn) < 0.06 && strength(rows, turn) > still.1 * 0.93)
        #expect(try strength(rows, tilt) < 0.06 && strength(columns, tilt) > still.0 * 0.93)
        // Half the turn, half the smear. And none at all is none.
        let half = try strength(columns, Sweep(from: Aim(yaw: -2.25, pitch: 0, fov: 80), to: Aim(yaw: 2.25, pitch: 0, fov: 80)))
        #expect(half > still.0 * 0.5 && half < still.0 * 0.8, "\(half / still.0)")
        #expect(try abs(strength(columns, Sweep(from: Self.ahead, to: Self.ahead)) - still.0) < 0.01)
        // Diving in: the middle stays sharp, the rest streams past.
        let dive = try Self.pixels(columns, nil, sweep: Sweep(from: Aim(yaw: 0, pitch: 0, fov: 100), to: Aim(yaw: 0, pitch: 0, fov: 64)), width: 200, height: 200), sharp = try Self.pixels(columns, nil, width: 200, height: 200)
        func spread(_ p: Pixels, _ xs: Range<Int>) -> Double { let v = xs.map { p[$0, 100].x }; return v.max()! - v.min()! }
        #expect(spread(dive, 90..<110) > spread(sharp, 90..<110) * 0.6 && spread(dive, 0..<30) < spread(sharp, 0..<30) * 0.5)
    }

    /// A planet that whirls round is smeared evenly right out to the corners, where it moves furthest. Too few samples show as dots.
    @Test func aWhirlIsSmooth() throws {
        let s = Self.shot { p in let v = 0.5 + 0.4 * sin(p.x * 360 * 2 * .pi / 12); return Vec3(v, v, v) }
        func rough(_ turn: Double) throws -> Double {
            let a = Aim(yaw: 0, pitch: -84, fov: 300), p = try Self.pixels(s, nil, a, sweep: turn == 0 ? nil : Sweep(from: Aim(yaw: -turn / 2, pitch: -84, fov: 300), to: Aim(yaw: turn / 2, pitch: -84, fov: 300)), width: 640, height: 360)
            // How much each pixel differs from the one beside it, away from the middle.
            var v: [Double] = []
            for y in stride(from: 6, to: 350, by: 7) {
                for x in stride(from: 4, to: 630, by: 5) where hypot(Double(x - 320), Double(y - 180)) > 120 { v.append(abs(p[x, y].x - p[x + 1, y].x)) }
            }
            return v.sorted()[v.count * 95 / 100]
        }
        let (still, whirl) = (try rough(0), try rough(24))
        #expect(still > 0.03 && whirl < 0.02, "\(still) \(whirl)")
    }

    /// Blue sky, green grass and skin all go to white, without turning into some other bright colour on the way.
    @Test func aFlashIsWhite() throws {
        for c in [Vec3(0.25, 0.5, 0.95), Vec3(0.3, 0.55, 0.15), Vec3(0.8, 0.6, 0.5), Vec3(0.1, 0.1, 0.1)] {
            let s = Self.shot { _ in c }, all = try stride(from: 0, through: 1, by: 0.125).map { try Self.pixels(s, Finish(Light(), .natural, flash: $0))[80, 80] }, light = all.map(Self.brightness), colour = all.map { $0.max() - $0.min() }
            #expect(zip(light, light.dropFirst()).allSatisfy { $1 >= $0 } && light.last! > 0.94, "\(light)")
            #expect(colour[4] < 0.45 * colour[0] + 0.01 && colour[6] < 0.1 && zip(colour, colour.dropFirst()).allSatisfy { $1 < $0 + 0.03 }, "\(colour)")
        }
        #expect(try Self.pixels(PainterTests.around, Finish(Light(), .plain, flash: 0)).data == Self.pixels(PainterTests.around, nil).data)
    }

    /// The sheets a picture is finished on are shared by all of them, also between threads.
    @Test func manyAtOnceComeOutRight() throws {
        let sizes = (0..<14).map { (90 + 17 * $0, 240 - 9 * $0) }, f = Finish(Light(lift: 0.6), .vivid), one = try sizes.map { try Self.pixels(PainterTests.around, f, width: $0.0, height: $0.1).data }
        nonisolated(unsafe) var wrong = 0
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 84) { k in
            let i = k % sizes.count, got = try? Self.pixels(PainterTests.around, f, width: sizes[i].0, height: sizes[i].1).data
            if got != one[i] { lock.withLock { wrong += 1 } }
        }
        #expect(wrong == 0)
    }

    // MARK: Out of files

    /// The known scene, as bright as you like.
    static func film(_ brightness: Double, frames: Int = 50) async throws -> Source {
        let url = Film.file("mp4")
        try await Film.write([.init(width: 1024, height: 512) { _, b in paint(b) { scene(sphere($0)) * brightness } }], to: url, frames: frames, step: CMTime(value: 1, timescale: 25), beeps: false)
        return try await Source.open(url)
    }

    @Test func theLightIsMeasured() async throws {
        let (day, dusk) = (try await Self.film(1), try await Self.film(0.3))
        func light(_ s: Source, _ aim: Aim) throws -> Light { try Meter.light(for: Clip(footage: UUID(), start: 0, end: 2, steady: .off, still: aim), from: s, .tall) }
        let a = try light(day, Self.ahead), b = try light(dusk, Self.ahead)
        #expect(abs(a.lift) < 0.35 && a.white > 0.85 && b.lift > a.lift + 0.15 && b.white < 0.7, "\(a) \(b)")
        // Seen from above there is mostly ground, so that says nothing.
        #expect(try light(dusk, Framing.planet(yaw: 0)) == Light())
        // Brighter in the end, though not as bright as day.
        let shot = try dusk.shot(at: 1), before = Self.brightness(Self.mean(try Self.pixels(shot, nil))), after = Self.brightness(Self.mean(try Self.pixels(shot, Finish(b, .natural))))
        #expect(after > before * 1.4 && after < 0.5, "\(before) \(after)")
    }

    @Test func aDraftComesWithLightAndWays() async throws {
        let sources = [try await Self.film(0.3, frames: 250), try await Self.film(1, frames: 250)]
        let films = sources.map { s in
            TolehCore.Film(s.footage(bookmark: Data()), Watched(duration: s.duration, glances: stride(from: 0.0, to: s.duration, by: 1).map { t in Glance(time: t, people: [], vistas: stride(from: -120.0, through: 180, by: 60).map { Vista(yaw: $0, beauty: $0 / 400) }, outdoors: 1) },
                                                                heard: Heard(), turning: [Double](repeating: 5, count: Int(s.duration / Watched.turnStep)), detail: 8))
        }
        let d = Director(films, Cast(films), Wishes(length: 15, feel: .lively, view: .close), .tall), takes = d.draft()
        let clips = try await Drafter.clips(takes, by: d, from: Dictionary(uniqueKeysWithValues: zip(films, sources).map { ($0.footage.id, $1) })) { _ in }
        #expect(clips.count == takes.count && clips.count > 2 && Set(clips.map(\.footage)).count == 2)
        #expect(clips.map(\.join) == d.joins(clips) && clips.allSatisfy { $0.join != .cut })
        for c in clips { #expect(c.footage == films[0].footage.id ? c.light.white < 0.75 : c.light.white > 0.8, "\(c.light)") }
        let none = Director(films, Cast(films), Wishes(length: 15, view: .close, swings: false), .tall), plain = try await Drafter.clips(none.draft(), by: none, from: [:]) { _ in }
        #expect(plain.allSatisfy { $0.join == .cut && $0.light == Light() } && !plain.isEmpty)
    }

    /// Every frame of the finished video is what the preview would show then: the look, the ways between clips, and the blur.
    @Test func theFinishedVideoIsWhatYouSaw() async throws {
        let (a, b) = (try await Self.film(0.4), try await Self.film(0.9)), (f, g) = (a.footage(bookmark: Data()), b.footage(bookmark: Data()))
        var p = Project(name: "Look", shape: .wide, footage: [f, g])
        p.mood = .vivid
        p.clips = [Clip(footage: f.id, start: 0, end: 1, steady: .off, still: Aim(yaw: 0, pitch: 0, fov: 80), light: Light(white: 0.7, lift: 1)),
                   Clip(footage: f.id, start: 1, end: 2, steady: .off, still: Aim(yaw: 90, pitch: 10, fov: 100), join: .swing, light: Light(lift: 0.5)),
                   Clip(footage: g.id, start: 0, end: 1, steady: .off, still: Aim(yaw: -60, pitch: 0, fov: 90), join: .roll),
                   Clip(footage: g.id, start: 1.2, end: 2, steady: .off, still: Aim(yaw: 60, pitch: 0, fov: 90), join: .dive, light: Light(colour: -1))]
        let url = Film.file("mp4"), sources = [f.id: a, g.id: b]
        try await Exporter.export(p, sources, ExportSettings(short: 360), to: url) { _ in }
        let frames = try await Film.readBack(url).frames
        #expect(frames.count == 95)
        var worst = 0.0, blurred = 0
        for (k, (t, got)) in frames.enumerated() {
            let (i, at) = p.place(at: t + 1e-4)!, s = sources[p.clips[i].footage]!, show = Showing(p, i), shot = try s.shot(at: at), time = shot.time, sweep = show.sweep(at: time, frame: 0.04)
            if sweep != nil { blurred += 1 }
            let look = Look(.flat(show.aim(at: time), aspect: 16.0 / 9), steady: .off, sweep: sweep, finish: Finish(show.light(at: time), .vivid)), want = Pixels(try #require(Painter.shared.image(shot, look, width: 640, height: 360, fine: true)))
            let off = got.off { want[min(639, Int($0.x * 640)), min(359, Int($0.y * 360))] }
            worst = max(worst, off.mean)
            #expect(off.mean < 0.03, "frame \(k) at \(t), clip \(i): \(off)")
        }
        #expect(blurred > 15 && blurred < 60)
        print("finished video: at most \(worst) from the preview, \(blurred) of \(frames.count) frames blurred")
        // Without the look it is another picture altogether.
        let plain = try Self.pixels(a.shot(at: 0.4), nil, p.clips[0].still, width: 640, height: 360)
        #expect(frames[10].1.off { plain[min(639, Int($0.x * 640)), min(359, Int($0.y * 360))] }.mean > 0.12)
    }
}
private extension Vec3 {
    func max() -> Double { simd_reduce_max(self) }
    func min() -> Double { simd_reduce_min(self) }
}
