import AVFoundation
import AVKit
import LinkPresentation
import MapKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The trip as a short video: the route drawn on as the replay plays, coloured by how you
/// travelled, a marker riding along, and the speed, mode, time of day and distance on top.
/// Portrait 1080×1920, 30 fps, about 20 s whatever the trip's length (TripTimeline.clock).
enum TripVideo {
    struct Options {
        var size = CGSize(width: 1080, height: 1920)
        var fps: Int32 = 30
        var seconds = 20.0
        var hold = 2.0              // the finished route stays on screen at the end (no summary)
        var unit: SpeedUnit = .kmh
        var title = "Trip"
        /// With a summary the video ends on the share picture's stats card: the video's own
        /// overlay (marker, title, speed panel) fades out, then the card fades in over the bare
        /// finished route and stays for `cardSeconds`. No double exposure of the two layouts.
        var summary: TripExport?
        var overlayFade = 0.4
        var cardFade = 0.6
        var cardSeconds = 5.0

        /// Everything after the route has finished drawing.
        var tail: Double { summary == nil ? hold : overlayFade + cardFade + cardSeconds }
        var totalSeconds: Double { seconds + tail }
    }

    enum Failure: Error { case empty, snapshot, writer(String) }

    /// Renders to a temporary .mp4 and returns its URL. `progress` gets 0…1 on the main actor.
    @MainActor
    static func render(timeline tl: TripTimeline, options o: Options,
                       progress: @escaping @Sendable @MainActor (Double) -> Void) async throws -> URL {
        guard tl.samples.count >= 2 else { throw Failure.empty }

        // Base map: the whole route with room around it, below the title and above the panel.
        let mapRect = CGRect(x: 0, y: 0, width: o.size.width, height: o.size.height)
        let routeArea = CGRect(x: 90, y: 330, width: o.size.width - 180, height: o.size.height - 330 - 560)
        let snapshot = try await baseMap(tl, size: o.size, routeArea: routeArea)
        let pts = tl.samples.map { snapshot.point(for: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
        let base = snapshot.image
        // The closing stats card, drawn once over this same map so the route doesn't move.
        var endCard: UIImage?
        if let e = o.summary {
            let painter = Painter(tl: tl, pts: pts, base: base, options: o, mapRect: mapRect)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            endCard = UIGraphicsImageRenderer(size: o.size, format: format).image { r in
                statsCard(r.cgContext, size: o.size, base: base, painter: painter, tl: tl, summary: e, unit: o.unit, title: o.title)
            }
        }
        // Frames are drawn and encoded off the main thread; cancelling the sheet stops it.
        let job = Task.detached(priority: .userInitiated) {
            try await encode(tl, pts: pts, base: base, endCard: endCard, mapRect: mapRect, options: o, progress: progress)
        }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    private static func encode(_ tl: TripTimeline, pts: [CGPoint], base: UIImage, endCard: UIImage?, mapRect: CGRect, options o: Options,
                               progress: @escaping @Sendable @MainActor (Double) -> Void) async throws -> URL {
        // Replaces the last video: only one is ever kept (ShareFiles).
        let url = try ShareFiles.fresh(.video).appendingPathComponent(fileName(o.title, tl.samples.first!.date, "mp4"))
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        // The closing card as the file's cover art (iTunes 'covr'): Finder, Quick Look and some
        // players use it as the thumbnail. Messages and Photos ignore it and take the first frame.
        if let jpeg = endCard?.jpegData(compressionQuality: 0.85) {
            let art = AVMutableMetadataItem()
            art.identifier = .iTunesMetadataCoverArt
            art.dataType = kCMMetadataBaseDataType_JPEG as String
            art.value = jpeg as NSData
            writer.metadata = [art]
        }
        // The index goes at the front of the file, so Messages and the like can start playing
        // (and upload) it without reading to the end first.
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(o.size.width),
            AVVideoHeightKey: Int(o.size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000,
                                              AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
            // Tagged Rec. 709 (HD video), so every player shows the same colours.
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(o.size.width),
            kCVPixelBufferHeightKey as String: Int(o.size.height),
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ])
        guard writer.canAdd(input) else { throw Failure.writer("input") }
        writer.add(input)
        guard writer.startWriting() else { throw Failure.writer(writer.error?.localizedDescription ?? "start") }
        writer.startSession(atSourceTime: .zero)

        let clock = tl.clock(videoSeconds: o.seconds)
        // One hidden frame of the closing card first (1/30 s): Messages and Photos make their
        // thumbnail from the first frame and ignore cover art, so this puts the stats there.
        let lead = endCard == nil ? 0 : 1
        let total = lead + Int(o.totalSeconds * Double(o.fps))
        let painter = Painter(tl: tl, pts: pts, base: base, options: o, mapRect: mapRect)

        for f in 0..<total {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            guard let pool = adaptor.pixelBufferPool else { throw Failure.writer("pool") }
            var buf: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buf)
            guard let buf else { throw Failure.writer("buffer") }
            if f < lead, let endCard {
                painter.overlay(endCard, alpha: 1, into: buf)
                if !adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: o.fps)) {
                    throw Failure.writer(writer.error?.localizedDescription ?? "append")
                }
                continue
            }
            let t = Double(f - lead) / Double(o.fps)
            let vt = t >= o.seconds ? tl.duration : clock(t)
            let u = t - o.seconds                       // time since the route finished
            let overlay = endCard == nil || u < 0 ? 1 : max(0, 1 - u / o.overlayFade)
            painter.draw(into: buf, vt: vt, fraction: min(1, t / o.seconds), overlay: overlay)
            if let endCard, u > o.overlayFade {
                painter.overlay(endCard, alpha: min(1, (u - o.overlayFade) / o.cardFade), into: buf)
            }
            if !adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: o.fps)) {
                throw Failure.writer(writer.error?.localizedDescription ?? "append")
            }
            if f % 15 == 0 { await progress(Double(f) / Double(total)) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.writer(writer.error?.localizedDescription ?? "finish") }
        await progress(1)
        return url
    }

    /// "Lancetta 2026-12-16 Munich trip.mp4": the name the file gets in Files, Mail or AirDrop.
    /// It is never the shared message's text: the share previews have empty titles for that.
    static func fileName(_ title: String, _ start: Date, _ ext: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|")).joined(separator: "-")
        return "Lancetta \(f.string(from: start)) \(safe).\(ext)"
    }

    /// A dark map snapshot framing the route inside `routeArea` of a `size` frame.
    fileprivate static func baseMap(_ tl: TripTimeline, size: CGSize, routeArea: CGRect) async throws -> MKMapSnapshotter.Snapshot {
        var rect = MKMapRect.null
        for s in tl.samples {
            let p = MKMapPoint(CLLocationCoordinate2D(latitude: s.lat, longitude: s.lon))
            rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 0, height: 0))
        }
        // At least ~400 m across, so a stroll around the block isn't a pixel-art zoom.
        let minSide = 400 * MKMapPointsPerMeterAtLatitude(tl.samples[0].lat)
        if rect.width < minSide { rect = rect.insetBy(dx: -(minSide - rect.width) / 2, dy: 0) }
        if rect.height < minSide { rect = rect.insetBy(dx: 0, dy: -(minSide - rect.height) / 2) }
        // Grow the rect so the route fills routeArea and the frame's aspect holds.
        let scale = max(rect.width / routeArea.width, rect.height / routeArea.height)
        let full = MKMapRect(x: rect.midX - (routeArea.midX) * scale,
                             y: rect.midY - (routeArea.midY) * scale,
                             width: size.width * scale, height: size.height * scale)
        let opts = MKMapSnapshotter.Options()
        opts.mapRect = full
        opts.size = size
        opts.scale = 1
        opts.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        opts.pointOfInterestFilter = .excludingAll
        let config = MKStandardMapConfiguration(emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        opts.preferredConfiguration = config
        return try await MKMapSnapshotter(options: opts).start()
    }

    /// Draws one frame. Kept apart so the precomputed bits (route points, colours, fonts) are
    /// made once.
    private final class Painter {
        let tl: TripTimeline
        let pts: [CGPoint]
        let base: UIImage
        let o: Options
        let mapRect: CGRect
        let colors: [String: UIColor]
        let modeRuns: [(mode: String, from: Double, to: Double)]   // as fractions of the video

        init(tl: TripTimeline, pts: [CGPoint], base: UIImage, options: Options, mapRect: CGRect) {
            self.tl = tl
            self.pts = pts
            self.base = base
            self.o = options
            self.mapRect = mapRect
            var c: [String: UIColor] = [:]
            for s in tl.samples where c[s.mode] == nil { c[s.mode] = UIColor(Travel(raw: s.mode).color) }
            colors = c
            // Mode bar: where each mode sits on the video's own timeline.
            let clock = tl.clock(videoSeconds: 1)
            var runs: [(String, Double, Double)] = []
            let steps = 400
            for i in 0...steps {
                let f = Double(i) / Double(steps)
                guard let m = tl.moment(at: clock(f)) else { continue }
                if let last = runs.last, last.0 == m.mode { runs[runs.count - 1].2 = f } else { runs.append((m.mode, f, f)) }
            }
            modeRuns = runs.map { (mode: $0.0, from: $0.1, to: $0.2) }
        }

        func color(_ mode: String) -> UIColor { colors[mode] ?? .systemBlue }

        /// The finished route, for the picture: every mode in its colour, start and finish marked.
        func drawWholeRoute(_ ctx: CGContext) {
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 18, color: UIColor.black.withAlphaComponent(0.6).cgColor)
            stroke(ctx, from: 0, to: pts.count - 1, end: nil, width: 11, alpha: 1)
            ctx.restoreGState()
            dot(ctx, pts[0], r: 15, fill: .white, ring: UIColor(white: 0.1, alpha: 1), ringWidth: 5)
            let end = pts[pts.count - 1]
            dot(ctx, end, r: 30, fill: color(tl.samples.last!.mode), ring: .white, ringWidth: 5)
            if let img = UIImage(systemName: "flag.checkered",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .bold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                img.draw(at: CGPoint(x: end.x - img.size.width / 2, y: end.y - img.size.height / 2))
            }
        }

        /// Draws `image` over the frame already in `buf` (the closing stats card fading in).
        func overlay(_ image: UIImage, alpha: Double, into buf: CVPixelBuffer) {
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buf),
                                      width: CVPixelBufferGetWidth(buf), height: CVPixelBufferGetHeight(buf),
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buf),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
            ctx.translateBy(x: 0, y: o.size.height)
            ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            defer { UIGraphicsPopContext() }
            image.draw(in: CGRect(origin: .zero, size: o.size), blendMode: .normal, alpha: CGFloat(alpha))
        }

        /// `overlay` (0…1) fades the marker, title and speed panel, leaving the map and route.
        func draw(into buf: CVPixelBuffer, vt: Double, fraction: Double, overlay: Double = 1) {
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buf),
                                      width: CVPixelBufferGetWidth(buf), height: CVPixelBufferGetHeight(buf),
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buf),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
            // UIKit coordinates: origin top left.
            ctx.translateBy(x: 0, y: o.size.height)
            ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            defer { UIGraphicsPopContext() }

            base.draw(in: mapRect)
            guard let m = tl.moment(at: vt) else { return }
            let here = point(m, vt)

            // The route still to come, faint; gaps between legs dashed.
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            stroke(ctx, from: 0, to: pts.count - 1, end: nil, width: 7, alpha: 0.28)
            // The route so far, in each mode's colour, with a soft glow.
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 18, color: UIColor.black.withAlphaComponent(0.6).cgColor)
            stroke(ctx, from: 0, to: m.index, end: here, width: 11, alpha: 1)
            ctx.restoreGState()

            // Start flag.
            dot(ctx, pts[0], r: 13, fill: .white, ring: UIColor(white: 0.1, alpha: 1))

            guard overlay > 0 else { return }
            // Everything from here on fades together, as one layer.
            ctx.setAlpha(CGFloat(overlay))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            defer { ctx.endTransparencyLayer() }

            // The marker: a disc in the mode's colour with its symbol.
            let c = color(m.mode)
            let r: CGFloat = 46
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 6), blur: 20, color: UIColor.black.withAlphaComponent(0.5).cgColor)
            dot(ctx, here, r: r, fill: c, ring: .white, ringWidth: 6)
            ctx.restoreGState()
            if let img = UIImage(systemName: Travel(raw: m.mode).symbol,
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 40, weight: .bold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let s = img.size
                img.draw(in: CGRect(x: here.x - s.width / 2, y: here.y - s.height / 2, width: s.width, height: s.height))
            }

            header(ctx)
            panel(ctx, m, fraction: fraction)
        }

        /// The marker's place on screen, between the points either side of `vt`.
        private func point(_ m: TripTimeline.Moment, _ vt: Double) -> CGPoint {
            let a = pts[m.index]
            guard m.index + 1 < pts.count, tl.samples[m.index + 1].leg == m.leg else { return a }
            let sa = tl.samples[m.index], sb = tl.samples[m.index + 1]
            let u = sb.vt > sa.vt ? max(0, min(1, (vt - sa.vt) / (sb.vt - sa.vt))) : 0
            let b = pts[m.index + 1]
            return CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u)
        }

        /// The stretch from sample i to i + 1 was estimated, not GPS (either end is an estimate).
        private func estimated(_ i: Int) -> Bool {
            i + 1 < tl.samples.count && (tl.samples[i].estimate != nil || tl.samples[i + 1].estimate != nil)
        }

        /// Strokes samples from…to (and on to `end`, which lies just past `to` in the same leg):
        /// one path per run of the same mode, a dashed straight line across each gap between legs.
        /// Stretches that were estimated rather than measured are dashed in the mode's colour.
        private func stroke(_ ctx: CGContext, from: Int, to: Int, end: CGPoint?, width: CGFloat, alpha: CGFloat) {
            guard to >= from else { return }
            var i = from
            while true {
                let mode = tl.samples[i].mode, leg = tl.samples[i].leg
                let est = estimated(i)
                let path = CGMutablePath()
                path.move(to: pts[i])
                var j = i
                while j < to, tl.samples[j + 1].leg == leg, estimated(j) == est {
                    j += 1
                    path.addLine(to: pts[j])
                    if tl.samples[j].mode != mode { break }
                }
                if j == to, let end { path.addLine(to: end) }
                // Round caps add a width to each dash: these read as dashes about twice as
                // long as the gaps.
                ctx.setLineDash(phase: 0, lengths: est ? [width * 0.8, width * 2.0] : [])
                ctx.setStrokeColor(color(mode).withAlphaComponent(alpha).cgColor)
                ctx.setLineWidth(width)
                ctx.addPath(path)
                ctx.strokePath()
                if j == to { break }
                if tl.samples[j + 1].leg != leg {
                    ctx.setStrokeColor(UIColor(white: 0.85, alpha: alpha * 0.6).cgColor)
                    ctx.setLineWidth(width * 0.45)
                    ctx.setLineDash(phase: 0, lengths: [width, width * 1.6])
                    ctx.move(to: pts[j])
                    ctx.addLine(to: pts[j + 1])
                    ctx.strokePath()
                    ctx.setLineDash(phase: 0, lengths: [])
                    i = j + 1
                } else {
                    i = j      // the next mode starts where this one ended
                }
            }
        }

        private func dot(_ ctx: CGContext, _ p: CGPoint, r: CGFloat, fill: UIColor, ring: UIColor, ringWidth: CGFloat = 4) {
            let rect = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
            ctx.setFillColor(fill.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(ring.cgColor)
            ctx.setLineWidth(ringWidth)
            ctx.strokeEllipse(in: rect.insetBy(dx: ringWidth / 2, dy: ringWidth / 2))
        }

        private func fade(_ ctx: CGContext, top: Bool, height: CGFloat) {
            let colors = [UIColor.black.withAlphaComponent(0.85).cgColor, UIColor.black.withAlphaComponent(0).cgColor] as CFArray
            guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
            let y0 = top ? 0 : o.size.height, y1 = top ? height : o.size.height - height
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: y0), end: CGPoint(x: 0, y: y1), options: [])
        }

        private func text(_ s: String, _ font: UIFont, _ color: UIColor, at p: CGPoint, align: NSTextAlignment = .left, width: CGFloat = 900) {
            let para = NSMutableParagraphStyle()
            para.alignment = align
            para.lineBreakMode = .byTruncatingTail
            let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
            let x = align == .right ? p.x - width : p.x
            a.draw(in: CGRect(x: x, y: p.y, width: width, height: font.lineHeight * 1.2))
        }

        private func header(_ ctx: CGContext) {
            fade(ctx, top: true, height: 330)
            let first = tl.samples.first!.date
            text(o.title, .systemFont(ofSize: 64, weight: .heavy), .white, at: CGPoint(x: 72, y: 110), width: o.size.width - 144)
            text(first.formatted(.dateTime.weekday(.wide).day().month(.wide).year()),
                 .systemFont(ofSize: 38, weight: .medium), UIColor(white: 1, alpha: 0.7), at: CGPoint(x: 72, y: 196))
        }

        private func panel(_ ctx: CGContext, _ m: TripTimeline.Moment, fraction: Double) {
            fade(ctx, top: false, height: 640)
            let left: CGFloat = 72, right = o.size.width - 72
            let c = color(m.mode)

            // Speed, big. An estimate: "≈", italic, and named in the corner.
            let speed = (m.estimate != nil ? "≈" : "") + o.unit.format(m.speed)
            var speedFont = UIFont.monospacedDigitSystemFont(ofSize: 190, weight: .heavy)
            if m.estimate != nil, let italic = speedFont.fontDescriptor.withSymbolicTraits(.traitItalic) {
                speedFont = UIFont(descriptor: italic, size: 190)
            }
            if let e = m.estimate {
                // Top right of the speed line, clear of up to four big digits.
                text("ESTIMATE · " + (e == .timetable ? "TIMETABLE" : "MOTION"), .systemFont(ofSize: 30, weight: .bold),
                     UIColor(IslandColor.estimate), at: CGPoint(x: right, y: o.size.height - 575), align: .right, width: 420)
            }
            text(speed, speedFont, .white, at: CGPoint(x: left - 8, y: o.size.height - 600))
            let w = (speed as NSString).size(withAttributes: [.font: speedFont]).width
            text(o.unit.rawValue, .systemFont(ofSize: 52, weight: .bold), UIColor(white: 1, alpha: 0.7),
                 at: CGPoint(x: left + w + 10, y: o.size.height - 455))

            // Mode, and the vehicle if known ("RE 1").
            let travel = Travel(raw: m.mode)
            let mode = [travel.label ?? "Stopped", m.label].compactMap { $0 }.joined(separator: " · ")
            let pill = CGRect(x: left, y: o.size.height - 360, width: 30, height: 30)
            ctx.setFillColor(c.cgColor)
            ctx.fillEllipse(in: pill)
            text(mode, .systemFont(ofSize: 48, weight: .semibold), .white, at: CGPoint(x: left + 48, y: o.size.height - 372), width: o.size.width - 200)

            // Time of day and distance so far.
            let clockFont = UIFont.monospacedDigitSystemFont(ofSize: 44, weight: .medium)
            text(m.date.formatted(date: .omitted, time: .shortened), clockFont, UIColor(white: 1, alpha: 0.85),
                 at: CGPoint(x: left, y: o.size.height - 290))
            let d = m.distance / o.unit.metersPerDistanceUnit
            text((d < 10 ? String(format: "%.1f", d) : String(Int(d.rounded()))) + " " + o.unit.distanceLabel,
                 clockFont, UIColor(white: 1, alpha: 0.85), at: CGPoint(x: right, y: o.size.height - 290), align: .right)

            // Progress bar in mode colours.
            let bar = CGRect(x: left, y: o.size.height - 200, width: right - left, height: 14)
            ctx.saveGState()
            ctx.addPath(UIBezierPath(roundedRect: bar, cornerRadius: 7).cgPath)
            ctx.clip()
            ctx.setFillColor(UIColor(white: 1, alpha: 0.18).cgColor)
            ctx.fill(bar)
            for run in modeRuns where run.from < fraction {
                let x0 = bar.minX + bar.width * run.from
                let x1 = bar.minX + bar.width * min(fraction, max(run.to, run.from + 0.0025))
                ctx.setFillColor(color(run.mode).cgColor)
                ctx.fill(CGRect(x: x0, y: bar.minY, width: x1 - x0, height: bar.height))
            }
            ctx.restoreGState()

            text("LANCETTA", .systemFont(ofSize: 30, weight: .black), UIColor(white: 1, alpha: 0.5),
                 at: CGPoint(x: right, y: o.size.height - 140), align: .right)
        }
    }
}

// MARK: - Picture

extension TripVideo {
    /// A 1080×1350 PNG card: the Lancetta logo and the trip's name and date over a dark map with
    /// the whole route coloured by mode, then distance, time door to door, top speed and the time
    /// spent in each mode.
    @MainActor
    static func picture(timeline tl: TripTimeline, summary e: TripExport, unit: SpeedUnit, title: String) async throws -> TripPicture {
        guard tl.samples.count >= 2 else { throw Failure.empty }
        let size = CGSize(width: 1080, height: 1350)
        let routeArea = CGRect(x: 90, y: 300, width: size.width - 180, height: size.height - 300 - 520)
        let snapshot = try await baseMap(tl, size: size, routeArea: routeArea)
        let pts = tl.samples.map { snapshot.point(for: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
        var o = Options()
        o.size = size
        o.unit = unit
        o.title = title
        let painter = Painter(tl: tl, pts: pts, base: snapshot.image, options: o, mapRect: CGRect(origin: .zero, size: size))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let png = UIGraphicsImageRenderer(size: size, format: format).pngData { r in
            statsCard(r.cgContext, size: size, base: snapshot.image, painter: painter, tl: tl, summary: e, unit: unit, title: title)
        }
        guard let image = UIImage(data: png) else { throw Failure.empty }
        return TripPicture(png: png, image: image, fileName: fileName(title, e.start, "png"))
    }

    /// The trip card: map, whole route, logo, title, date and stats. The share picture is one of
    /// these (1080×1350), and the video ends on one drawn over its own map (1080×1920).
    private static func statsCard(_ ctx: CGContext, size: CGSize, base: UIImage, painter: Painter, tl: TripTimeline,
                                  summary e: TripExport, unit: SpeedUnit, title: String) {
        base.draw(in: CGRect(origin: .zero, size: size))
        painter.drawWholeRoute(ctx)
        // Solid enough under the text that map labels don't show through.
        fadeBand(ctx, size: size, top: true, height: 340, solid: 230)
        fadeBand(ctx, size: size, top: false, height: 720, solid: 500)

        // Logo and wordmark.
        let left: CGFloat = 64, right = size.width - 64
        if let logo = UIImage(named: "PaywallIcon") {
            let rect = CGRect(x: left, y: 56, width: 88, height: 88)
            ctx.saveGState()
            ctx.addPath(UIBezierPath(roundedRect: rect, cornerRadius: 20).cgPath)
            ctx.clip()
            logo.draw(in: rect)
            ctx.restoreGState()
        }
        card(NSAttributedString(string: "LANCETTA", attributes: [
            .font: UIFont.systemFont(ofSize: 40, weight: .black), .foregroundColor: UIColor.white, .kern: 6]),
             at: CGPoint(x: left + 112, y: 76))
        card(e.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year()), size: 32,
             weight: .medium, color: UIColor(white: 1, alpha: 0.7), at: CGPoint(x: right, y: 84), align: .right, width: 400)
        card(title, size: 60, weight: .heavy, color: .white, at: CGPoint(x: left, y: 170), width: size.width - 2 * left)

        // Stats.
        let d = e.distance_m / unit.metersPerDistanceUnit
        let est = e.estimated_s ?? 0
        let stats: [(String, String)] = [
            ((est > 0 ? "≈" : "") + (d < 10 ? String(format: "%.1f", d) : String(Int(d.rounded()))) + " " + unit.distanceLabel, "DISTANCE"),
            (duration(e.door_to_door_s), "DOOR TO DOOR"),
            (unit.format(e.max_speed_mps) + " " + unit.rawValue, "TOP SPEED"),
        ]
        let col = (right - left) / 3
        for (i, st) in stats.enumerated() {
            let x = left + col * CGFloat(i)
            card(st.0, size: 58, weight: .heavy, color: .white, at: CGPoint(x: x, y: size.height - 470), width: col - 16, mono: true)
            card(st.1, size: 24, weight: .bold, color: UIColor(white: 1, alpha: 0.55), at: CGPoint(x: x, y: size.height - 392), width: col - 16)
        }

        // Time per mode: a bar, then the biggest four with their symbols.
        let modes = e.modes.filter { $0.seconds >= 30 && $0.mode != Travel.idle.rawValue }
        let total = max(1, modes.map(\.seconds).reduce(0, +))
        let bar = CGRect(x: left, y: size.height - 300, width: right - left, height: 18)
        ctx.saveGState()
        ctx.addPath(UIBezierPath(roundedRect: bar, cornerRadius: 9).cgPath)
        ctx.clip()
        ctx.setFillColor(UIColor(white: 1, alpha: 0.18).cgColor)
        ctx.fill(bar)
        // In the order travelled, so the bar reads like the trip.
        var x = bar.minX
        var order: [String] = []
        for s in tl.samples where order.last != s.mode && !order.contains(s.mode) { order.append(s.mode) }
        for m in order {
            guard let mt = modes.first(where: { $0.mode == m }) else { continue }
            let w = bar.width * mt.seconds / total
            ctx.setFillColor(painter.color(m).cgColor)
            ctx.fill(CGRect(x: x, y: bar.minY, width: w, height: bar.height))
            x += w
        }
        ctx.restoreGState()
        let chipW = (right - left) / 4
        for (i, mt) in modes.prefix(4).enumerated() {
            let travel = Travel(raw: mt.mode)
            let cx = left + chipW * CGFloat(i)
            if let img = UIImage(systemName: travel.symbol,
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .bold))?
                .withTintColor(painter.color(mt.mode), renderingMode: .alwaysOriginal) {
                img.draw(at: CGPoint(x: cx, y: size.height - 248))
            }
            card(duration(mt.seconds), size: 32, weight: .semibold, color: .white,
                 at: CGPoint(x: cx, y: size.height - 196), width: chipW - 12, mono: true)
            card(travel.rawValue.capitalized, size: 24, weight: .medium, color: UIColor(white: 1, alpha: 0.55),
                 at: CGPoint(x: cx, y: size.height - 154), width: chipW - 12)
        }
        let avg = e.recorded_s > 0 ? e.distance_m / e.recorded_s : 0
        card("Avg \(unit.format(avg)) \(unit.rawValue) while recording · \(e.legs.count == 1 ? "1 leg" : "\(e.legs.count) legs")",
             size: 26, weight: .medium, color: UIColor(white: 1, alpha: 0.5), at: CGPoint(x: left, y: size.height - 84),
             width: right - left)
        if est > 0 {
            // Without GPS for part of it: say how much, and that it's the dashed part.
            card("≈ \(duration(est)) estimated without GPS (dashed) · top speed from GPS only",
                 size: 26, weight: .semibold, color: UIColor(IslandColor.estimate), at: CGPoint(x: left, y: size.height - 48),
                 width: right - left)
        }
    }

    private static func duration(_ s: Double) -> String {
        let m = Int((s / 60).rounded())
        return m < 60 ? "\(max(m, 1)) min" : "\(m / 60) h \(m % 60) min"
    }

    /// Dark from the edge for `solid` points, then fading out by `height`.
    private static func fadeBand(_ ctx: CGContext, size: CGSize, top: Bool, height: CGFloat, solid: CGFloat) {
        let dark = UIColor(white: 0.04, alpha: 0.94).cgColor
        let colors = [dark, dark, UIColor.black.withAlphaComponent(0).cgColor] as CFArray
        guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                                 locations: [0, solid / height, 1]) else { return }
        let y0 = top ? 0 : size.height, y1 = top ? height : size.height - height
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: y0), end: CGPoint(x: 0, y: y1), options: [])
    }

    private static func card(_ s: String, size: CGFloat, weight: UIFont.Weight, color: UIColor, at p: CGPoint,
                             align: NSTextAlignment = .left, width: CGFloat = 900, mono: Bool = false) {
        let font = mono ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : UIFont.systemFont(ofSize: size, weight: weight)
        card(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color]),
             at: align == .right ? CGPoint(x: p.x - width, y: p.y) : p, align: align, width: width)
    }

    private static func card(_ a: NSAttributedString, at p: CGPoint, align: NSTextAlignment = .left, width: CGFloat = 900) {
        let m = NSMutableAttributedString(attributedString: a)
        let para = NSMutableParagraphStyle()
        para.alignment = align
        para.lineBreakMode = .byTruncatingTail
        m.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: m.length))
        m.draw(with: CGRect(x: p.x, y: p.y, width: width, height: 200), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }
}

/// The trip picture, kept in memory. It's written to disk only when shared (`file()`), as
/// "Lancetta <date> <name>.png", replacing the last picture shared (ShareFiles).
struct TripPicture {
    let png: Data
    let image: UIImage
    let fileName: String

    /// Writes the PNG for the share sheet and returns its URL.
    func file() throws -> URL {
        let url = try ShareFiles.fresh(.picture).appendingPathComponent(fileName)
        try png.write(to: url, options: .atomic)
        return url
    }

    /// Renders the picture for these legs (TripVideo.picture).
    @MainActor
    static func make(store: TripStore, legIds: [UUID], name: String?, title: String, unit: SpeedUnit) async throws -> TripPicture {
        let legs = legIds.compactMap(store.leg).sorted { $0.start < $1.start }
        guard let e = store.export(legIds: legIds, name: name, app: TripJSONFile.appVersion) else { throw TripVideo.Failure.empty }
        let tl = TripTimeline(legs: legs, points: store.points(for:))
        return try await TripVideo.picture(timeline: tl, summary: e, unit: unit, title: title)
    }
}

/// Makes the video with a progress bar, plays it back, and offers it to the share sheet.
struct TripVideoSheet: View {
    let timeline: TripTimeline
    let title: String
    let unit: SpeedUnit
    /// The trip's stats, for the closing card (same as the share picture's).
    let summary: TripExport?
    @Environment(\.dismiss) private var dismiss
    @State private var progress = 0.0
    @State private var url: URL?
    @State private var thumbnail: UIImage?
    @State private var failed: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let url {
                    VideoPlayer(player: AVPlayer(url: url))
                        .aspectRatio(9 / 16, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                    // The plain file URL, the way Photos and Files share a video: Messages sends it
                    // as a playable movie with no text, and the sheet offers Save Video.
                    Button {
                        FileShare.present(url: url, type: .mpeg4Movie, preview: thumbnail)
                    } label: {
                        Label("Share video", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.speedoRed)
                } else if let failed {
                    ContentUnavailableView("Couldn't make the video", systemImage: "exclamationmark.triangle",
                                           description: Text(failed))
                } else {
                    Spacer()
                    ProgressView(value: progress) {
                        Text("Making the video…")
                    } currentValueLabel: {
                        Text("\(Int(progress * 100))%")
                    }
                    .tint(.speedoRed)
                    Text("Keep Lancetta open while it renders.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .padding()
            .navigationTitle("Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
        // The video goes when the sheet closes: anything shared from it was copied by then.
        .onDisappear { ShareFiles.clear(.video) }
        .task {
            do {
                let options = TripVideo.Options(unit: unit, title: title, summary: summary)
                url = try await TripVideo.render(timeline: timeline, options: options) { progress = $0 }
                if let url {
                    // The share sheet's preview: the closing stats card (or the finished route).
                    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    gen.appliesPreferredTrackTransform = true
                    let at = CMTime(seconds: options.totalSeconds - 0.5, preferredTimescale: 30)
                    if let cg = try? await gen.image(at: at).image {
                        thumbnail = UIImage(cgImage: cg)
                    }
                }
            } catch is CancellationError {
            } catch {
                failed = "\(error)"
            }
        }
    }
}

/// Shares a rendered picture or video through UIActivityViewController as its file URL, with
/// nothing else: no text, no subject, no link. The message stays empty; only the file goes.
///
/// Not ShareLink with a Transferable. A non-empty SharePreview title is typed into the message
/// as text ("Return to Munich.png"), and an empty one makes the movie arrive as "Video", with no
/// extension, which Quick Look won't play (it offers "Copy to VLC" instead). A file URL keeps
/// "Lancetta <date> <name>.mp4/.png", so Messages sends a playable video or an inline image.
@MainActor
enum FileShare {
    static func present(url: URL, type: UTType, preview: UIImage?) {
        let item = FileShareItem(url: url, type: type, preview: preview)
        let vc = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        guard let top = topController() else { return }
        if let pop = vc.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 80, width: 0, height: 0)
        }
        top.present(vc, animated: true)
    }

    /// The front-most view controller (the video sheet, or the trip screen after its menu closes).
    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

/// One file for the share sheet: the file URL itself, typed (public.png / public.mpeg-4), with
/// an empty subject. The link metadata only draws the sheet's own header (thumbnail and file
/// name); it is not sent.
final class FileShareItem: NSObject, UIActivityItemSource {
    let url: URL
    let type: UTType
    let preview: UIImage?

    init(url: URL, type: UTType, preview: UIImage?) {
        self.url = url
        self.type = type
        self.preview = preview
    }

    func activityViewControllerPlaceholderItem(_ vc: UIActivityViewController) -> Any { url }

    func activityViewController(_ vc: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? { url }

    func activityViewController(_ vc: UIActivityViewController, dataTypeIdentifierForActivityType type: UIActivity.ActivityType?) -> String {
        self.type.identifier
    }

    func activityViewController(_ vc: UIActivityViewController, subjectForActivityType type: UIActivity.ActivityType?) -> String { "" }

    func activityViewControllerLinkMetadata(_ vc: UIActivityViewController) -> LPLinkMetadata? {
        let m = LPLinkMetadata()
        m.originalURL = url
        m.url = url
        m.title = url.deletingPathExtension().lastPathComponent
        if let preview {
            m.imageProvider = NSItemProvider(object: preview)
            m.iconProvider = NSItemProvider(object: preview)
        }
        return m
    }
}

/// The files made for sharing live in tmp/Lancetta/<kind>/, and each new one replaces the last
/// of its kind, so at most one picture, one video and one JSON export sit on disk. The video
/// also goes when its sheet closes, and the whole folder (with older builds' tmp/Lancetta-<uuid>
/// folders) is cleared at launch. The share sheet has copied a file by the time it's replaced.
enum ShareFiles {
    enum Kind: String { case picture, video, json }

    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Lancetta", isDirectory: true) }

    /// An empty folder for a new file of this kind; the previous one is deleted.
    static func fresh(_ kind: Kind) throws -> URL {
        let dir = root.appendingPathComponent(kind.rawValue, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func clear(_ kind: Kind) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(kind.rawValue, isDirectory: true))
    }

    /// Everything shared before, and what builds up to 33 left behind in tmp's top level:
    /// Lancetta-<uuid>/ folders and "Lancetta <date> <name>" .json, .mp4 and .png files.
    /// Only the app writes to its tmp, so every "Lancetta" name there is ours.
    static func clearAll() {
        let fm = FileManager.default
        try? fm.removeItem(at: root)
        let tmp = fm.temporaryDirectory
        for name in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? []
        where name.hasPrefix("Lancetta") {
            try? fm.removeItem(at: tmp.appendingPathComponent(name))
        }
    }
}
