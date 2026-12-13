import MacarokAudio
import MacarokCore
import SwiftUI

/// Renders all 8 native 60 FPS GPU-accelerated SwiftUI Canvas visualizers.
struct NativeVisualizersView: View {
    let style: NativeVisualizerStyle
    let frame: AudioVisualizationFrame
    let time: TimeInterval
    let track: TrackRecord?
    let model: AppModel

    /// A reference, so advancing the caps does not invalidate the view a second time per frame.
    @State private var peakHold = SpectrumPeakHold()

    var body: some View {
        ZStack {
            switch style {
            case .winampSpectrum:
                winampSpectrumCanvas(peakCaps: peakHold.advance(spectrum: frame.spectrum, time: time))
            case .phosphorOscilloscope:
                phosphorOscilloscopeCanvas
            case .albumCoverHalo:
                albumCoverHaloView
            case .analogVUMeters:
                analogVUMetersCanvas
            case .synthwaveHorizon:
                synthwaveHorizonCanvas
            case .radialMirrorWaves:
                radialMirrorWavesCanvas
            case .starfieldWarp:
                starfieldWarpCanvas
            case .auroraPlasma:
                auroraPlasmaCanvas
            }
        }
    }

    // MARK: - 1. Winamp Classic Spectrum (64 LED bars + falling peak caps)

    private func winampSpectrumCanvas(peakCaps: [Float]) -> some View {
        Canvas { ctx, size in
            let signpost = VisualizerSignposts.signposter.beginInterval("Canvas", "\(style.rawValue)")
            defer { VisualizerSignposts.signposter.endInterval("Canvas", signpost) }
            // Deep CRT backdrop with subtle grid
            let backdrop = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Color(red: 0.03, green: 0.04, blue: 0.07), Color(red: 0.01, green: 0.015, blue: 0.03)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height))
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: backdrop)

            let padX = max(16.0, size.width * 0.04)
            let padY = max(24.0, size.height * 0.1)
            let plotW = max(1, size.width - padX * 2)
            let plotH = max(1, size.height - padY * 2)

            let bands = 48
            let spacing = max(2.0, plotW * 0.005)
            let barW = max(2.0, (plotW - spacing * CGFloat(bands - 1)) / CGFloat(bands))
            let ledH: CGFloat = max(3.0, min(6.0, plotH / 38.0))
            let ledGap: CGFloat = 2.0
            let pitch = ledH + ledGap
            let maxLeds = max(1, Int(plotH / pitch))
            let base = padY + plotH
            // LED index where amber, then red, start (same thresholds as one colour per LED).
            let amberStart = (0..<maxLeds).first { CGFloat($0) / CGFloat(maxLeds) > 0.52 } ?? maxLeds
            let redStart = (0..<maxLeds).first { CGFloat($0) / CGFloat(maxLeds) > 0.80 } ?? maxLeds

            // Each band is at most three solid segments; the gaps between LEDs are then cut by
            // filling the gap rows with the backdrop. ~200 rectangles a frame instead of ~1,500.
            var green = Path(), amber = Path(), red = Path(), caps = Path()
            func segment(_ path: inout Path, x: CGFloat, from low: Int, to high: Int) {
                guard high > low else { return }
                path.addRect(CGRect(x: x, y: base - CGFloat(high) * pitch, width: barW, height: CGFloat(high - low) * pitch - ledGap))
            }
            for i in 0..<bands {
                let specIdx = min(frame.spectrum.count - 1, Int(Double(i) / Double(bands) * Double(frame.spectrum.count)))
                let level = CGFloat(frame.spectrum[specIdx])
                let capLevel = specIdx < peakCaps.count ? CGFloat(peakCaps[specIdx]) : 0
                let litLeds = Int((level * CGFloat(maxLeds)).rounded())
                let x = padX + CGFloat(i) * (barW + spacing)
                segment(&green, x: x, from: 0, to: min(litLeds, amberStart))
                segment(&amber, x: x, from: amberStart, to: min(litLeds, redStart))
                segment(&red, x: x, from: redStart, to: litLeds)

                // Bright white/cyan falling peak hold cap
                if capLevel > 0.015 {
                    let capY = padY + plotH - capLevel * plotH - ledH
                    let capRect = CGRect(x: x, y: max(padY, capY), width: barW, height: max(2.5, ledH * 0.8))
                    caps.addRoundedRect(in: capRect, cornerSize: CGSize(width: 1, height: 1))
                }
            }
            ctx.fill(green, with: .color(Color(red: 0.14, green: 0.92, blue: 0.45)))
            ctx.fill(amber, with: .color(Color(red: 1.0, green: 0.80, blue: 0.15)))
            ctx.fill(red, with: .color(Color(red: 1.0, green: 0.22, blue: 0.24)))
            var gaps = Path()
            // Segments already end one gap short, so zone boundaries need no extra row.
            for led in stride(from: 1, to: maxLeds, by: 1) where led != amberStart && led != redStart {
                gaps.addRect(CGRect(x: padX, y: base - CGFloat(led) * pitch - ledGap, width: plotW, height: ledGap))
            }
            ctx.fill(gaps, with: backdrop)

            // Faint horizontal dB lines
            for step in 0...4 {
                let y = padY + plotH * CGFloat(step) / 4.0
                var line = Path()
                line.move(to: CGPoint(x: padX, y: y))
                line.addLine(to: CGPoint(x: padX + plotW, y: y))
                ctx.stroke(line, with: .color(.white.opacity(0.06)), lineWidth: 1)
            }
            ctx.fill(caps, with: .color(Color(red: 0.85, green: 0.98, blue: 1.0)))
        }
    }

    // MARK: - 2. Phosphor Oscilloscope (Dual-beam stereo CRT)

    private var phosphorOscilloscopeCanvas: some View {
        Canvas { ctx, size in
            let signpost = VisualizerSignposts.signposter.beginInterval("Canvas", "\(style.rawValue)")
            defer { VisualizerSignposts.signposter.endInterval("Canvas", signpost) }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                Gradient(colors: [Color(red: 0.02, green: 0.09, blue: 0.07), Color(red: 0.005, green: 0.02, blue: 0.02)]),
                center: CGPoint(x: size.width / 2, y: size.height / 2),
                startRadius: 10, endRadius: max(size.width, size.height) * 0.7
            ))

            // Graticule grid
            let cols = 10, rows = 6
            for c in 1..<cols {
                let x = size.width * CGFloat(c) / CGFloat(cols)
                var p = Path(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(p, with: .color(Color.green.opacity(c == cols / 2 ? 0.18 : 0.07)), lineWidth: 1)
            }
            for r in 1..<rows {
                let y = size.height * CGFloat(r) / CGFloat(rows)
                var p = Path(); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(p, with: .color(Color.green.opacity(r == rows / 2 ? 0.22 : 0.07)), lineWidth: 1)
            }

            func buildWavePath(_ samples: [Float], centerY: CGFloat, amp: CGFloat) -> Path {
                var p = Path()
                let n = samples.count
                guard n > 1 else { return p }
                let step = size.width / CGFloat(n - 1)
                for i in 0..<n {
                    let x = CGFloat(i) * step
                    let y = centerY - CGFloat(samples[i]) * amp
                    if i == 0 { p.move(to: CGPoint(x: x, y: y)) }
                    else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
                return p
            }

            let amp = size.height * 0.26
            let leftPath = buildWavePath(frame.leftWaveform, centerY: size.height * 0.36, amp: amp)
            let rightPath = buildWavePath(frame.rightWaveform, centerY: size.height * 0.64, amp: amp)

            // Phosphor outer glow + bright core
            ctx.stroke(leftPath, with: .color(Color(red: 0.15, green: 1.0, blue: 0.55).opacity(0.24)), lineWidth: 9)
            ctx.stroke(leftPath, with: .color(Color(red: 0.35, green: 1.0, blue: 0.68).opacity(0.55)), lineWidth: 4)
            ctx.stroke(leftPath, with: .color(Color(red: 0.85, green: 1.0, blue: 0.92)), lineWidth: 1.8)

            ctx.stroke(rightPath, with: .color(Color(red: 0.12, green: 0.82, blue: 1.0).opacity(0.24)), lineWidth: 9)
            ctx.stroke(rightPath, with: .color(Color(red: 0.35, green: 0.90, blue: 1.0).opacity(0.55)), lineWidth: 4)
            ctx.stroke(rightPath, with: .color(Color(red: 0.86, green: 0.97, blue: 1.0)), lineWidth: 1.8)
        }
    }

    // MARK: - 3. Album Cover Halo (Artwork + Radial Beat-Reactive Spectrum)

    private var albumCoverHaloView: some View {
        GeometryReader { geo in
            let minDim = min(geo.size.width, geo.size.height)
            let coverSize = max(96, min(260, minDim * 0.36))
            let pulse = 1.0 + CGFloat(frame.bass * 0.08 + frame.beat * 0.07)

            ZStack {
                Canvas { ctx, size in
                    let signpost = VisualizerSignposts.signposter.beginInterval("Canvas", "\(style.rawValue)")
                    defer { VisualizerSignposts.signposter.endInterval("Canvas", signpost) }
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let baseR = coverSize * 0.58 * pulse
                    let maxBar = min(size.width, size.height) * 0.24

                    // Ambient color wash
                    let hue = (time * 0.03).truncatingRemainder(dividingBy: 1.0)
                    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                        Gradient(colors: [
                            Color(hue: hue, saturation: 0.55, brightness: 0.22 + Double(frame.bass) * 0.18),
                            Color(red: 0.03, green: 0.03, blue: 0.06)
                        ]),
                        center: center,
                        startRadius: coverSize * 0.25,
                        endRadius: max(size.width, size.height) * 0.68
                    ))

                    // Soft pulsing shockwave rings on beat
                    for rIdx in 0..<3 {
                        let ringR = baseR + CGFloat(rIdx) * 34 + CGFloat(frame.beat) * 24
                        let rect = CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2)
                        ctx.stroke(
                            Path(ellipseIn: rect),
                            with: .color(Color(hue: (hue + Double(rIdx) * 0.12).truncatingRemainder(dividingBy: 1.0), saturation: 0.75, brightness: 0.95).opacity(0.18 + Double(frame.beat) * 0.2)),
                            lineWidth: 1.5
                        )
                    }

                    // 96 radial frequency bars mirrored smoothly around the cover
                    let barCount = 96
                    for i in 0..<barCount {
                        let angle = (Double(i) / Double(barCount)) * 2.0 * .pi - .pi / 2.0
                        let mirroredIdx = i < barCount / 2 ? i : (barCount - 1 - i)
                        let specIdx = min(frame.spectrum.count - 1, mirroredIdx * frame.spectrum.count / (barCount / 2))
                        let energy = CGFloat(frame.spectrum[specIdx])
                        let len = max(5, energy * maxBar)

                        let p0 = CGPoint(x: center.x + cos(angle) * baseR, y: center.y + sin(angle) * baseR)
                        let p1 = CGPoint(x: center.x + cos(angle) * (baseR + len), y: center.y + sin(angle) * (baseR + len))
                        var path = Path()
                        path.move(to: p0)
                        path.addLine(to: p1)
                        let barHue = (hue + Double(i) / Double(barCount) * 0.45).truncatingRemainder(dividingBy: 1.0)
                        ctx.stroke(
                            path,
                            with: .color(Color(hue: barHue, saturation: 0.85, brightness: 0.65 + Double(energy) * 0.35)),
                            style: StrokeStyle(lineWidth: max(2.5, minDim * 0.006), lineCap: .round)
                        )
                    }
                }

                ArtworkView(track: track, model: model, cornerRadius: coverSize / 2)
                    .frame(width: coverSize, height: coverSize)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(.white.opacity(0.28 + Double(frame.beat) * 0.4), lineWidth: 2.5))
                    .shadow(color: .black.opacity(0.65), radius: 24, y: 10)
                    .scaleEffect(pulse)
            }
        }
    }

    // MARK: - 4. Analog VU Meters (Warm Vintage Stereo Hi-Fi Needles)

    private var analogVUMetersCanvas: some View {
        Canvas { ctx, size in
            let signpost = VisualizerSignposts.signposter.beginInterval("Canvas", "\(style.rawValue)")
            defer { VisualizerSignposts.signposter.endInterval("Canvas", signpost) }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Color(red: 0.09, green: 0.08, blue: 0.07), Color(red: 0.04, green: 0.035, blue: 0.03)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)
            ))

            let isWide = size.width >= size.height * 1.15
            let pad: CGFloat = max(18, min(size.width, size.height) * 0.06)
            let gap: CGFloat = 20

            let rects: [(CGRect, String, Float)]
            if isWide {
                let w = (size.width - pad * 2 - gap) / 2
                let h = min(size.height - pad * 2, w * 0.72)
                let y = (size.height - h) / 2
                rects = [
                    (CGRect(x: pad, y: y, width: w, height: h), "LEFT", frame.peakLeft),
                    (CGRect(x: pad + w + gap, y: y, width: w, height: h), "RIGHT", frame.peakRight)
                ]
            } else {
                let h = (size.height - pad * 2 - gap) / 2
                let w = min(size.width - pad * 2, h * 1.45)
                let x = (size.width - w) / 2
                rects = [
                    (CGRect(x: x, y: pad, width: w, height: h), "LEFT", frame.peakLeft),
                    (CGRect(x: x, y: pad + h + gap, width: w, height: h), "RIGHT", frame.peakRight)
                ]
            }

            for (rect, label, level) in rects {
                drawVUMeter(ctx: &ctx, rect: rect, channel: label, level: level)
            }
        }
    }

    private func drawVUMeter(ctx: inout GraphicsContext, rect: CGRect, channel: String, level: Float) {
        let bezel = Path(roundedRect: rect, cornerRadius: 14)
        ctx.fill(bezel, with: .color(Color(red: 0.14, green: 0.13, blue: 0.12)))
        ctx.stroke(bezel, with: .color(.white.opacity(0.12)), lineWidth: 1.5)

        let faceRect = rect.insetBy(dx: 10, dy: 10)
        let face = Path(roundedRect: faceRect, cornerRadius: 9)
        ctx.fill(face, with: .radialGradient(
            Gradient(colors: [
                Color(red: 0.99, green: 0.92, blue: 0.72),
                Color(red: 0.89, green: 0.76, blue: 0.48)
            ]),
            center: CGPoint(x: faceRect.midX, y: faceRect.minY + faceRect.height * 0.25),
            startRadius: 10,
            endRadius: max(faceRect.width, faceRect.height) * 0.8
        ))
        ctx.stroke(face, with: .color(.black.opacity(0.35)), lineWidth: 2)

        let pivot = CGPoint(x: faceRect.midX, y: faceRect.maxY + faceRect.height * 0.16)
        let radius = min(faceRect.width * 0.56, faceRect.height * 0.96)
        let minAngle = -Double.pi * 0.72
        let maxAngle = -Double.pi * 0.28

        // Scale arc (black zone + red overload zone)
        let redStart = minAngle + (maxAngle - minAngle) * 0.72
        var normalArc = Path()
        normalArc.addArc(center: pivot, radius: radius * 0.88, startAngle: .radians(minAngle), endAngle: .radians(redStart), clockwise: false)
        ctx.stroke(normalArc, with: .color(.black.opacity(0.75)), lineWidth: 2.5)

        var redArc = Path()
        redArc.addArc(center: pivot, radius: radius * 0.88, startAngle: .radians(redStart), endAngle: .radians(maxAngle), clockwise: false)
        ctx.stroke(redArc, with: .color(Color(red: 0.82, green: 0.12, blue: 0.10)), lineWidth: 4.0)

        // Tick marks
        for t in 0...10 {
            let frac = Double(t) / 10.0
            let a = minAngle + (maxAngle - minAngle) * frac
            let r0 = radius * 0.82
            let r1 = radius * (t % 2 == 0 ? 0.94 : 0.89)
            var tick = Path()
            tick.move(to: CGPoint(x: pivot.x + cos(a) * r0, y: pivot.y + sin(a) * r0))
            tick.addLine(to: CGPoint(x: pivot.x + cos(a) * r1, y: pivot.y + sin(a) * r1))
            ctx.stroke(tick, with: .color(frac >= 0.72 ? Color(red: 0.82, green: 0.12, blue: 0.10) : .black.opacity(0.7)), lineWidth: t % 2 == 0 ? 2 : 1)
        }

        // Labels
        // Verbatim: a localized key re-reads the strings table on every frame (~75% of this meter).
        ctx.draw(Text(verbatim: "VU").font(.system(size: max(14, faceRect.height * 0.14), weight: .bold, design: .serif)).foregroundColor(.black.opacity(0.72)),
                 at: CGPoint(x: faceRect.midX, y: faceRect.midY + faceRect.height * 0.12))
        ctx.draw(Text(channel).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(.black.opacity(0.55)),
                 at: CGPoint(x: faceRect.minX + 28, y: faceRect.maxY - 14))

        // Peak LED indicator
        let isHot = level > 0.78
        let ledRect = CGRect(x: faceRect.maxX - 24, y: faceRect.minY + 12, width: 10, height: 10)
        ctx.fill(Path(ellipseIn: ledRect), with: .color(isHot ? Color.red : Color.red.opacity(0.18)))

        // Needle
        let clamped = Double(max(0, min(1, pow(Double(level), 0.72))))
        let needleAngle = minAngle + (maxAngle - minAngle) * clamped
        let tip = CGPoint(x: pivot.x + cos(needleAngle) * radius * 0.95, y: pivot.y + sin(needleAngle) * radius * 0.95)
        var shadowNeedle = Path()
        shadowNeedle.move(to: CGPoint(x: pivot.x + 2, y: pivot.y + 2))
        shadowNeedle.addLine(to: CGPoint(x: tip.x + 2, y: tip.y + 2))
        ctx.clip(to: face)
        ctx.stroke(shadowNeedle, with: .color(.black.opacity(0.22)), lineWidth: 3)

        var needle = Path()
        needle.move(to: pivot)
        needle.addLine(to: tip)
        ctx.stroke(needle, with: .color(Color(red: 0.15, green: 0.08, blue: 0.05)), lineWidth: 2.2)
    }

    // MARK: - 5. Synthwave Horizon (Outrun sun + perspective neon grid + mountains)

    private var synthwaveHorizonCanvas: some View {
        Canvas { ctx, size in
            let signpost = VisualizerSignposts.signposter.beginInterval("Canvas", "\(style.rawValue)")
            defer { VisualizerSignposts.signposter.endInterval("Canvas", signpost) }
            let horizonY = size.height * 0.56

            // Sky gradient
            let skyRect = CGRect(x: 0, y: 0, width: size.width, height: horizonY)
            ctx.fill(Path(skyRect), with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0.05, green: 0.01, blue: 0.14),
                    Color(red: 0.24, green: 0.03, blue: 0.34),
                    Color(red: 0.78, green: 0.16, blue: 0.45)
                ]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: horizonY)
            ))

            // Pulsing retro sun
            let sunR = min(size.width, size.height) * (0.19 + CGFloat(frame.bass) * 0.03)
            let sunCenter = CGPoint(x: size.width / 2, y: horizonY - sunR * 0.38)
            let sunRect = CGRect(x: sunCenter.x - sunR, y: sunCenter.y - sunR, width: sunR * 2, height: sunR * 2)
            ctx.fill(Path(ellipseIn: sunRect), with: .linearGradient(
                Gradient(colors: [Color(red: 1.0, green: 0.92, blue: 0.30), Color(red: 1.0, green: 0.18, blue: 0.52)]),
                startPoint: CGPoint(x: sunCenter.x, y: sunRect.minY),
                endPoint: CGPoint(x: sunCenter.x, y: sunRect.maxY)
            ))
            // Classic sun scanline cutouts
            for s in 0..<6 {
                let sliceY = sunCenter.y + CGFloat(s) * (sunR * 0.14)
                let sliceH = max(2, CGFloat(s + 1) * 1.4)
                ctx.fill(Path(CGRect(x: sunRect.minX, y: sliceY, width: sunRect.width, height: sliceH)),
                         with: .color(Color(red: 0.24, green: 0.03, blue: 0.34)))
            }

            // Spectrum mountain skyline silhouette
            var mountain = Path()
            mountain.move(to: CGPoint(x: 0, y: horizonY))
            let pts = 64
            for i in 0..<pts {
                let x = size.width * CGFloat(i) / CGFloat(pts - 1)
                let distFromCenter = abs(Double(i) / Double(pts - 1) - 0.5) * 2.0
                let specIdx = min(frame.spectrum.count - 1, Int(distFromCenter * Double(frame.spectrum.count - 1)))
                let energy = CGFloat(frame.spectrum[specIdx])
                let peak = (0.18 + CGFloat(distFromCenter) * 0.82) * energy * size.height * 0.24
                mountain.addLine(to: CGPoint(x: x, y: horizonY - peak))
            }
            mountain.addLine(to: CGPoint(x: size.width, y: horizonY))
            mountain.closeSubpath()
            ctx.fill(mountain, with: .color(Color(red: 0.08, green: 0.02, blue: 0.18)))
            ctx.stroke(mountain, with: .color(Color(red: 0.0, green: 0.92, blue: 1.0).opacity(0.85)), lineWidth: 2)

            // Ground plane
            let groundRect = CGRect(x: 0, y: horizonY, width: size.width, height: size.height - horizonY)
            ctx.fill(Path(groundRect), with: .linearGradient(
                Gradient(colors: [Color(red: 0.12, green: 0.02, blue: 0.22), Color(red: 0.03, green: 0.005, blue: 0.08)]),
                startPoint: CGPoint(x: 0, y: horizonY), endPoint: CGPoint(x: 0, y: size.height)
            ))

            // Animated perspective grid
            let gridColor = Color(red: 1.0, green: 0.22, blue: 0.78).opacity(0.55 + Double(frame.beat) * 0.35)
            let verticalLines = 18
            for i in -verticalLines...verticalLines {
                var p = Path()
                let topX = size.width / 2 + CGFloat(i) * (size.width * 0.035)
                let bottomX = size.width / 2 + CGFloat(i) * (size.width * 0.20)
                p.move(to: CGPoint(x: topX, y: horizonY))
                p.addLine(to: CGPoint(x: bottomX, y: size.height))
                ctx.stroke(p, with: .color(gridColor.opacity(0.55)), lineWidth: 1.2)
            }

            let speed = (time * 1.15).truncatingRemainder(dividingBy: 1.0)
            for row in 0..<12 {
                let t = (Double(row) + speed) / 12.0
                let eased = pow(t, 2.3)
                let y = horizonY + CGFloat(eased) * (size.height - horizonY)
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y))
                p.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(p, with: .color(gridColor.opacity(0.25 + eased * 0.65)), lineWidth: 1.0 + CGFloat(eased) * 1.4)
            }
        }
    }

    // MARK: - 6. Radial Mirror Waves

    private var radialMirrorWavesCanvas: some View {
        Canvas { ctx, size in
            let signpost = VisualizerSignposts.signposter.beginInterval("Canvas", "\(style.rawValue)")
            defer { VisualizerSignposts.signposter.endInterval("Canvas", signpost) }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.02, green: 0.02, blue: 0.05)))
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let minDim = min(size.width, size.height)
            let baseRadius = minDim * 0.19

            for layer in 0..<3 {
                var path = Path()
                let samples = 128
                let layerScale = 1.0 + CGFloat(layer) * 0.28
                let rotOffset = time * (layer % 2 == 0 ? 0.35 : -0.25) + Double(layer) * 0.8

                for i in 0...samples {
                    let angle = Double(i) / Double(samples) * 2.0 * .pi + rotOffset
                    let specIdx = min(frame.spectrum.count - 1, (i * 2) % frame.spectrum.count)
                    let wfIdx = min(frame.leftWaveform.count - 1, (i * 4) % frame.leftWaveform.count)
                    let energy = CGFloat(frame.spectrum[specIdx]) * minDim * 0.16
                    let wave = CGFloat(frame.leftWaveform[wfIdx]) * minDim * 0.05
                    let r = baseRadius * layerScale + energy + wave
                    let pt = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                path.closeSubpath()

                let hue = (time * 0.06 + Double(layer) * 0.28).truncatingRemainder(dividingBy: 1.0)
                ctx.stroke(path, with: .color(Color(hue: hue, saturation: 0.9, brightness: 1.0).opacity(0.28)), lineWidth: 8)
                ctx.stroke(path, with: .color(Color(hue: hue, saturation: 0.85, brightness: 1.0).opacity(0.92)), lineWidth: 2.2)
            }
        }
    }

    // MARK: - 7. Starfield Warp (Audio-accelerated hyperspace)

    private var starfieldWarpCanvas: some View {
        Canvas { ctx, size in
            let signpost = VisualizerSignposts.signposter.beginInterval("Canvas", "\(style.rawValue)")
            defer { VisualizerSignposts.signposter.endInterval("Canvas", signpost) }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                Gradient(colors: [Color(red: 0.04, green: 0.05, blue: 0.14), Color(red: 0.005, green: 0.005, blue: 0.02)]),
                center: CGPoint(x: size.width / 2, y: size.height / 2),
                startRadius: 0, endRadius: max(size.width, size.height) * 0.7
            ))

            let cx = size.width / 2
            let cy = size.height / 2
            let starCount = 240
            let warp = 0.55 + Double(frame.bass) * 1.4 + Double(frame.beat) * 1.2

            for i in 0..<starCount {
                // Deterministic pseudo-random per star
                let seed1 = sin(Double(i) * 12.9898) * 43_758.5453
                let seed2 = sin(Double(i) * 78.233) * 43_758.5453
                let angle = (seed1 - floor(seed1)) * 2.0 * .pi
                let spread = 0.08 + (seed2 - floor(seed2)) * 0.92
                let phase = ((seed1 * 3.17).truncatingRemainder(dividingBy: 1.0) + 1.0).truncatingRemainder(dividingBy: 1.0)
                let z = 1.0 - (phase + time * (0.28 + spread * 0.35)).truncatingRemainder(dividingBy: 1.0)
                let clampedZ = max(0.03, z)

                let proj = CGFloat(spread / clampedZ) * min(size.width, size.height) * 0.36
                let x = cx + cos(angle) * proj
                let y = cy + sin(angle) * proj
                guard x >= -20, x <= size.width + 20, y >= -20, y <= size.height + 20 else { continue }

                let tailScale = max(0.0, 1.0 - 0.04 * warp / clampedZ)
                let x0 = cx + cos(angle) * proj * CGFloat(tailScale)
                let y0 = cy + sin(angle) * proj * CGFloat(tailScale)

                let brightness = min(1.0, (1.0 - clampedZ) * 1.3)
                let hue = (0.55 + Double(i % 24) * 0.015 + Double(frame.treble) * 0.15).truncatingRemainder(dividingBy: 1.0)
                var streak = Path()
                streak.move(to: CGPoint(x: x0, y: y0))
                streak.addLine(to: CGPoint(x: x, y: y))
                ctx.stroke(
                    streak,
                    with: .color(Color(hue: hue, saturation: 0.45, brightness: brightness)),
                    style: StrokeStyle(lineWidth: max(1.0, CGFloat(1.0 - clampedZ) * 3.0), lineCap: .round)
                )
            }
        }
    }

    // MARK: - 8. Aurora Plasma (Flowing Northern Lights Ribbons)

    private var auroraPlasmaCanvas: some View {
        Canvas { ctx, size in
            let signpost = VisualizerSignposts.signposter.beginInterval("Canvas", "\(style.rawValue)")
            defer { VisualizerSignposts.signposter.endInterval("Canvas", signpost) }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Color(red: 0.01, green: 0.02, blue: 0.08), Color(red: 0.02, green: 0.06, blue: 0.11)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)
            ))

            let ribbons = 5
            let steps = 48
            for r in 0..<ribbons {
                let baseY = size.height * (0.28 + CGFloat(r) * 0.13)
                var upper = [CGPoint]()
                var lower = [CGPoint]()
                let ribbonAmp = size.height * (0.09 + CGFloat(frame.mid) * 0.12)

                for i in 0...steps {
                    let frac = Double(i) / Double(steps)
                    let x = size.width * CGFloat(frac)
                    let specIdx = min(frame.spectrum.count - 1, (i + r * 7) % frame.spectrum.count)
                    let energy = Double(frame.spectrum[specIdx])
                    let sway = sin(frac * 5.0 + time * (0.7 + Double(r) * 0.18) + Double(r))
                        * cos(frac * 2.5 - time * 0.4)
                    let yCenter = baseY + CGFloat(sway) * ribbonAmp
                    let thickness = CGFloat(18.0 + energy * 95.0)
                    upper.append(CGPoint(x: x, y: yCenter - thickness))
                    lower.append(CGPoint(x: x, y: yCenter + thickness * 0.45))
                }

                var poly = Path()
                poly.move(to: upper[0])
                for pt in upper.dropFirst() { poly.addLine(to: pt) }
                for pt in lower.reversed() { poly.addLine(to: pt) }
                poly.closeSubpath()

                let hue = (0.38 + Double(r) * 0.09 + sin(time * 0.15) * 0.08).truncatingRemainder(dividingBy: 1.0)
                ctx.fill(poly, with: .linearGradient(
                    Gradient(colors: [
                        Color(hue: hue, saturation: 0.85, brightness: 0.95).opacity(0.02),
                        Color(hue: hue, saturation: 0.90, brightness: 1.0).opacity(0.32 + Double(frame.rms) * 0.25),
                        Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1.0), saturation: 0.85, brightness: 0.9).opacity(0.02)
                    ]),
                    startPoint: CGPoint(x: 0, y: baseY - 100),
                    endPoint: CGPoint(x: 0, y: baseY + 100)
                ))
            }
        }
    }
}

/// Winamp-style falling peak caps. Advances once per new time value, scaled to the elapsed time,
/// so the caps fall at the same speed whatever frame rate the visualizer runs at.
final class SpectrumPeakHold {
    private(set) var caps = [Float](repeating: 0, count: 64)
    private var velocities = [Float](repeating: 0, count: 64)
    private var lastTime: TimeInterval?

    func advance(spectrum: [Float], time: TimeInterval) -> [Float] {
        guard time != lastTime else { return caps }
        let steps = Float(lastTime.map { min(6, max(0, (time - $0) * 60)) } ?? 1)
        lastTime = time
        let count = min(caps.count, spectrum.count)
        for i in 0..<count {
            let value = spectrum[i]
            if value >= caps[i] {
                caps[i] = value
                velocities[i] = 0
            } else {
                velocities[i] += 0.0018 * steps
                caps[i] = max(0, caps[i] - velocities[i] * steps)
            }
        }
        return caps
    }
}
