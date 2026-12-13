// Run from the repository root: swift scripts/GenerateIcons.swift [app.jpeg status.png]
import CoreGraphics
import Foundation
import ImageIO

struct IconError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func readImage(_ path: String) throws -> CGImage {
    let url = URL(fileURLWithPath: path)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw IconError("Cannot read \(path)")
    }
    return image
}

func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
    let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 4 * width, space: space, bitmapInfo: format) else {
        throw IconError("Cannot create RGBA bitmap")
    }
    context.interpolationQuality = .high
    return context
}

func writePNG(_ context: CGContext, to url: URL) throws {
    guard let image = context.makeImage(),
          let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
    else { throw IconError("Cannot create \(url.path)") }
    CGImageDestinationAddImage(output, image, nil)
    guard CGImageDestinationFinalize(output) else { throw IconError("Cannot encode \(url.path)") }
}

func appArtwork(_ source: CGImage) throws -> CGImage {
    let canvas = try bitmap(1024, 1024)
    let side: CGFloat = 824
    // Match the diagonal inset of a 22.37% corner with a continuous superellipse.
    // The normalized shape satisfies |x|^n + |y|^n = 1.
    let diagonal = 1 - 2 * 0.2237 * (1 - 1 / sqrt(2.0))
    let n = -log(2.0) / log(diagonal)
    let path = CGMutablePath()
    for i in 0..<1024 {
        let theta = Double(i) * .pi / 512
        let x = cos(theta), y = sin(theta)
        let r = Double(side / 2) / pow(pow(abs(x), n) + pow(abs(y), n), 1 / n)
        let point = CGPoint(x: 512 + r * x, y: 512 + r * y)
        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()

    canvas.setShadow(offset: CGSize(width: 0, height: -12), blur: 24,
                     color: CGColor(gray: 0, alpha: 0.24))
    canvas.beginTransparencyLayer(auxiliaryInfo: nil)
    canvas.saveGState()
    canvas.addPath(path)
    canvas.clip()
    let scale = side / CGFloat(min(source.width, source.height))
    let w = CGFloat(source.width) * scale, h = CGFloat(source.height) * scale
    canvas.draw(source, in: CGRect(x: 512 - w / 2, y: 512 - h / 2, width: w, height: h))
    // The JPEG includes the background. Feather the enlarged mark into the
    // original texture before reaching the edge of the unchanged silhouette.
    let zoom: CGFloat = 1.2
    let center = CGPoint(x: 512, y: 512)
    guard let fade = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(),
                                colorComponents: [0, 1, 0, 0], locations: [0, 1], count: 2)
    else { throw IconError("Cannot create artwork mask") }
    canvas.beginTransparencyLayer(auxiliaryInfo: nil)
    canvas.draw(source, in: CGRect(x: 512 - w * zoom / 2, y: 512 - h * zoom / 2,
                                   width: w * zoom, height: h * zoom))
    canvas.setBlendMode(.destinationIn)
    canvas.drawRadialGradient(fade, startCenter: center, startRadius: side * 0.42,
                              endCenter: center, endRadius: side * 0.49,
                              options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    canvas.endTransparencyLayer()
    canvas.restoreGState()
    canvas.endTransparencyLayer()
    guard let image = canvas.makeImage() else { throw IconError("Cannot render app artwork") }
    return image
}

func statusArtwork(_ source: CGImage) throws -> CGImage {
    let width = source.width, height = source.height
    let context = try bitmap(width, height)
    context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let data = context.data else { throw IconError("Cannot read template pixels") }
    let rgba = data.assumingMemoryBound(to: UInt8.self)
    var left = width, top = height, right = -1, bottom = -1
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            // Premultiplied RGB gives A * (1 - luminance) even on translucent input.
            let red = Int(rgba[i]), green = Int(rgba[i + 1]), blue = Int(rgba[i + 2])
            let luminance = (2126 * red + 7152 * green + 722 * blue + 5000) / 10000
            let alpha = UInt8(clamping: Int(rgba[i + 3]) - luminance)
            rgba[i] = 0
            rgba[i + 1] = 0
            rgba[i + 2] = 0
            rgba[i + 3] = alpha
            // Ignore near-white noise only when measuring the crop.
            if alpha > 8 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
    }
    guard right >= left, bottom >= top else { throw IconError("Empty status icon") }
    let bounds = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    guard let image = context.makeImage()?.cropping(to: bounds) else {
        throw IconError("Cannot crop status icon")
    }
    return image
}

func generate() throws {
    let args = CommandLine.arguments
    guard args.count == 1 || args.count == 3 else {
        throw IconError("Expected either no arguments or two image paths")
    }
    let artwork = try appArtwork(readImage(args.count == 3 ? args[1] : "assets/RiftIcon.jpeg"))
    let template = try statusArtwork(readImage(args.count == 3 ? args[2] : "assets/RiftStatusIcon.png"))
    let files = FileManager.default
    let temp = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let iconset = temp.appendingPathComponent("AppIcon.iconset")
    try files.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: temp) }

    for size in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = size * scale
            let context = try bitmap(pixels, pixels)
            context.draw(artwork, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
            let suffix = scale == 1 ? "" : "@2x"
            let name = "icon_\(size)x\(size)\(suffix).png"
            try writePNG(context, to: iconset.appendingPathComponent(name))
        }
    }

    let icon = temp.appendingPathComponent("AppIcon.icns")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", "-o", icon.path, iconset.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw IconError("iconutil failed") }

    let root = URL(fileURLWithPath: files.currentDirectoryPath)
    let resources = root.appendingPathComponent("Resources")
    try files.createDirectory(at: resources, withIntermediateDirectories: true)
    for pixels in [18, 36] {
        let context = try bitmap(pixels, pixels)
        let side = CGFloat(pixels)
        let scale = side * 0.8 / CGFloat(max(template.width, template.height))
        let w = CGFloat(template.width) * scale, h = CGFloat(template.height) * scale
        context.draw(template, in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        let name = pixels == 18 ? "MenuBarIcon.png" : "MenuBarIcon@2x.png"
        try writePNG(context, to: resources.appendingPathComponent(name))
    }
    try Data(contentsOf: icon).write(to: root.appendingPathComponent("AppIcon.icns"), options: .atomic)
}

do {
    try generate()
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
