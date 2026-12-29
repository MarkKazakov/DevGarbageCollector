import SwiftUI

struct Daylight: View {
    let data: WallData
    let highlight: Group?
    let dark: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        Bricks(data: data, highlight: highlight, dark: dark, loose: Double(data.looseCount))
            .animation(reduce ? nil : .easeOut(duration: 0.23), value: data.looseCount)
            .clipped().accessibilityElement(children: .ignore).accessibilityAddTraits(.isImage)
            .accessibilityLabel(data.description)
    }
}

private struct Bricks: View, Animatable {
    let data: WallData
    let highlight: Group?
    let dark: Bool
    nonisolated var loose: Double
    nonisolated var animatableData: Double {
        get { loose }
        set { loose = newValue }
    }

    private func random(_ i: Int) -> Double {
        let value = sin(Double(i) * 127.1 + 311.7) * 43758.5453
        return value - floor(value)
    }

    var body: some View {
        Canvas(opaque: true, rendersAsynchronously: true) { ctx, size in
            let w = size.width
            let h = size.height
            guard w > 0, h > 0 else { return }
            let sky = dark ? [Color(rgb: 0x1a3c78), Color(rgb: 0x4173b4)] : [Color(rgb: 0xa9d6f8), Color(rgb: 0xeaf6fe)]
            ctx.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(Gradient(colors: sky), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            let r = h * 0.245
            let x = min(w - r, max(r, w * (1 - data.sun)))
            ctx.fill(
                Path(ellipseIn: CGRect(x: x - r, y: h * 0.345 - r, width: 2 * r, height: 2 * r)),
                with: .color(Color(rgb: dark ? 0xf6e7bd : 0xffcb45)))
            let rows = max(1, Int((h / sqrt(w * h / (2 * Double(data.count)))).rounded()))
            let ph = h / Double(rows)
            let pw = w * Double(rows) / Double(data.count)
            let gap = max(0.9, ph * 0.15)
            let bw = max(0.1, pw - gap)
            let bh = max(0.1, ph - gap)
            let brick = Path(roundedRect: CGRect(x: -bw / 2, y: -bh / 2, width: bw, height: bh), cornerRadius: min(1.6, ph * 0.2))
            let dot = Path(ellipseIn: CGRect(x: -ph * 0.165, y: -ph * 0.165, width: ph * 0.33, height: ph * 0.33))
            let dash = Path(
                roundedRect: CGRect(x: -bw * 0.26, y: -ph * 0.09, width: bw * 0.52, height: ph * 0.18), cornerRadius: ph * 0.09)
            let edge = Double(data.cells.count) / Double(rows) * pw
            let mortar = Color(rgb: dark ? 0x1c1f25 : 0x4f5766)
            let base = dark ? SIMD3<Double>(72, 78, 91) : SIMD3<Double>(110, 119, 135)
            let clay = dark ? SIMD3<Double>(216, 143, 100) : SIMD3<Double>(204, 107, 61)
            let light = dark ? SIMD3<Double>(150, 184, 232) : SIMD3<Double>(255, 246, 226)
            let mark = Color(rgb: dark ? 0x2a1709 : 0xfff6ea)
            for (i, cell) in data.cells.enumerated() {
                let row = rows - 1 - i % rows
                let x = Double(i / rows) * pw - (row % 2 == 1 ? pw / 2 : 0)
                let y = Double(row) * ph
                let soft = min(1, max(0, loose - Double(data.cells.count - 1 - i)))
                let held = cell.style == .held
                let near = exp(-max(0, edge - x) / (w * 0.12)) * 0.34
                let wall = base + (light - base) * near
                let rgb = wall + (clay - wall) * (held ? 1 : soft) + (random(i) - 0.5) * (dark ? 13 : 17)
                var c = ctx
                if soft < 1 {
                    c.opacity = 1 - soft
                    c.fill(Path(CGRect(x: x - 0.3, y: y - 0.3, width: pw + 0.6, height: ph + 0.6)), with: .color(mortar))
                }
                c.opacity = highlight != nil && highlight != cell.group ? (cell.group == nil ? 0.72 : 0.38) : 1
                let r2 = random(i + 5000) - 0.5
                let r3 = random(i + 9000) - 0.5
                c.translateBy(x: x + pw / 2 + soft * r2 * 1.1, y: y + ph / 2 + soft * r3 * 0.9)
                if soft > 0 {
                    c.rotate(by: .radians(soft * r2 * 0.2))
                    c.scaleBy(x: 1 - soft * 0.1, y: 1 - soft * 0.1)
                    if soft > 0.5 {
                        var shadow = c
                        shadow.translateBy(x: 0, y: ph * 0.17)
                        shadow.fill(brick, with: .color(Color(rgb: dark ? 0x15171c : 0x7a3413)))
                    }
                }
                c.fill(brick, with: .color(Color(.sRGB, red: rgb.x / 255, green: rgb.y / 255, blue: rgb.z / 255)))
                if held { c.fill(dash, with: .color(mark)) }
                if cell.style == .marked || cell.style == .dotted {
                    c.fill(dot, with: .color(cell.style == .marked ? .white : mark))
                }
            }
        }
    }
}
