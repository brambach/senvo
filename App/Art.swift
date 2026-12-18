import SwiftUI

/// Vector artwork for the two fictional sample attachments.
struct CoverArt: View {
    var coast: Bool

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 400, y: size.height / 245)
            let sky = Gradient(colors: coast
                ? [ink(0x50B8D6), ink(0xFEEDC6)]
                : [ink(0xF58447), ink(0xFFE29E)])
            context.fill(Path(CGRect(x: 0, y: 0, width: 400, height: 245)),
                         with: .linearGradient(sky, startPoint: .zero, endPoint: CGPoint(x: 0, y: 155)))
            let sun = coast ? CGRect(x: 83, y: 70, width: 66, height: 66) :
                               CGRect(x: 261, y: 47, width: 83, height: 83)
            context.fill(Path(ellipseIn: sun), with: .color(ink(0xFFF6D6)))
            if coast { shoreline(&context) } else { ridges(&context) }
            birds(&context, x: coast ? 248 : 181, y: coast ? 71 : 82)
            let title = Text("Field Guide").font(.system(size: 33, weight: .medium, design: .serif))
                .foregroundColor(.white)
            context.draw(title, at: CGPoint(x: 19, y: 6), anchor: .topLeading)
            let edition = Text(coast ? "SUMMER  /  02" : "SUMMER  /  01")
                .font(.system(size: 10, weight: .bold)).tracking(3).foregroundColor(.white)
            context.draw(edition, at: CGPoint(x: 22, y: 50), anchor: .topLeading)
        }
        .aspectRatio(400.0 / 245.0, contentMode: .fit)
        .clipped()
        .accessibilityLabel(coast ? "Field Guide, coastline cover" : "Field Guide, ridgeline cover")
    }

    private func ink(_ rgb: Int) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }

    private func layer(_ canvas: inout GraphicsContext, _ color: Int, _ vertices: [(CGFloat, CGFloat)]) {
        guard let start = vertices.first else { return }
        var path = Path()
        path.move(to: CGPoint(x: start.0, y: start.1))
        for (x, y) in vertices.dropFirst() { path.addLine(to: CGPoint(x: x, y: y)) }
        path.closeSubpath()
        canvas.fill(path, with: .color(ink(color)))
    }

    private func shoreline(_ c: inout GraphicsContext) {
        layer(&c, 0x70B3BC, [(0,128),(95,135),(220,120),(273,90),(340,86),(400,60),(400,158),(0,158)])
        layer(&c, 0x378E99, [(120,155),(226,140),(297,113),(335,106),(379,74),(400,67),(400,160)])
        layer(&c, 0x6FD3D2, [(0,150),(400,150),(400,245),(0,245)])
        layer(&c, 0x216884, [(400,98),(338,123),(322,150),(221,162),(400,164)])
        layer(&c, 0xFFF5D2, [(71,153),(150,153),(121,155),(100,155)])
        layer(&c, 0xFFF5D2, [(62,160),(130,160),(141,162),(93,162)])
        layer(&c, 0xFFF5D2, [(132,178),(180,178),(148,180)])
        layer(&c, 0xFFF5D2, [(155,196),(271,196),(211,198)])
        layer(&c, 0x216A78, [(0,114),(47,137),(60,153),(117,177),(0,177)])
        layer(&c, 0x0A4455, [(0,126),(31,138),(44,168),(86,176),(103,196),(178,210),(246,245),(0,245)])
        layer(&c, 0x074556, [(400,150),(371,161),(352,186),(304,197),(281,218),(217,230),(198,245),(400,245)])
        layer(&c, 0xFDFBE8, [(208,159),(208,187),(191,187)])
        layer(&c, 0xFDFBE8, [(211,169),(211,187),(221,187)])
        layer(&c, 0xFDFBE8, [(188,189),(224,189),(217,194),(195,194)])
    }

    private func ridges(_ c: inout GraphicsContext) {
        layer(&c, 0xEC9560, [(0,114),(88,124),(147,110),(176,119),(215,100),(248,118),(281,115),(302,131),(400,90),(400,245),(0,245)])
        layer(&c, 0xD96341, [(0,87),(64,125),(126,129),(154,139),(210,131),(244,146),(352,119),(400,130),(400,245),(0,245)])
        layer(&c, 0xA64136, [(0,116),(74,147),(129,149),(219,181),(308,151),(353,141),(400,112),(400,245),(0,245)])
        layer(&c, 0x683044, [(400,132),(329,155),(238,197),(172,199),(0,149),(0,245),(400,245)])
        layer(&c, 0x34233A, [(0,137),(71,180),(120,186),(179,210),(232,219),(313,245),(0,245)])
        for i in 0..<37 {
            let x = CGFloat(i) * 5
            let h = 11 + CGFloat((i * 23) % 43) * (1 - x / 220)
            let y = 155 + x * 0.4
            layer(&c, 0x34233A, [(x,y-h),(x-0.15*h,y-0.45*h),(x-0.09*h,y-0.45*h),
                                 (x-0.23*h,y+3),(x+0.23*h,y+3),(x+0.09*h,y-0.45*h),(x+0.15*h,y-0.45*h)])
        }
    }

    private func birds(_ c: inout GraphicsContext, x: CGFloat, y: CGFloat) {
        var path = Path()
        for dx: CGFloat in [0, 26] {
            let base = y - dx * 0.43
            path.move(to: CGPoint(x: x+dx, y: base))
            path.addQuadCurve(to: CGPoint(x: x+dx+10, y: base+4), control: CGPoint(x: x+dx+6, y: base-1))
            path.addQuadCurve(to: CGPoint(x: x+dx+20, y: base-3), control: CGPoint(x: x+dx+13, y: base-3))
        }
        c.stroke(path, with: .color(ink(0x253745)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
    }
}
