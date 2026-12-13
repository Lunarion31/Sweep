import SwiftUI

@main
struct MakeIcon {
  @MainActor static func main() throws {
    _ = NSApplication.shared
    for size in [16, 32, 128, 256, 512] {
      for scale in [1, 2] {
        let d = CGFloat(size)
        let mark = RoundedRectangle(cornerRadius: d * 0.18, style: .continuous)
          .fill(Color(white: 0.09))
          .overlay { SweepMark().fill(.white).padding(d * 0.14) }
          .frame(width: d * 0.8, height: d * 0.8).shadow(
            color: .black.opacity(0.28), radius: d * 0.025, y: d * 0.02
          ).frame(width: d, height: d)
        let renderer = ImageRenderer(content: mark)
        renderer.scale = CGFloat(scale)
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
        try bitmap.representation(using: .png, properties: [:])!.write(
          to: URL(fileURLWithPath: ".build/Sweep.iconset/" + name))
      }
    }
  }
}
