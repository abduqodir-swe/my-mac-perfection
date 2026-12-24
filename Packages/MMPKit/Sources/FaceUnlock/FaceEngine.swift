import CoreImage
import CoreML
import Vision

/// Кадр → лицо → выравнивание → отпечаток. Всё на этом Mac: Vision ищет лицо, модель SFace считает отпечаток.
/// Зовётся только с очереди камеры, по одному кадру.
nonisolated final class FaceEngine: @unchecked Sendable {
    private let model: MLModel
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private let face: CVPixelBuffer
    private var turn = 0

    enum Failure: Error { case noModel }

    convenience init() throws {
        guard let url = Bundle.main.url(forResource: "SFace", withExtension: "mlmodelc") else { throw Failure.noModel }
        try self.init(compiled: url)
    }

    init(compiled url: URL) throws {
        let c = MLModelConfiguration()
        c.computeUnits = .all
        model = try MLModel(contentsOf: url, configuration: c)
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, FaceAlign.side, FaceAlign.side, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &b)
        guard let b else { throw Failure.noModel }
        face = b
    }

    func analyze(_ px: CVPixelBuffer) throws -> FaceFrame {
        let handler = VNImageRequestHandler(cvPixelBuffer: px)
        let find = VNDetectFaceRectanglesRequest()
        try handler.perform([find])
        var out = FaceFrame()
        guard let all = find.results, let main = all.max(by: { $0.boundingBox.height < $1.boundingBox.height }) else { return out }
        // Мелкие лица на фоне (постер, прохожий вдалеке) не считаем.
        out.faces = all.filter { $0.boundingBox.height > main.boundingBox.height * 0.4 }.count
        let deg = 180 / Double.pi
        out.yaw = (main.yaw?.doubleValue ?? 0) * deg
        out.pitch = (main.pitch?.doubleValue ?? 0) * deg
        out.roll = (main.roll?.doubleValue ?? 0) * deg
        out.size = main.boundingBox.height

        let marks = VNDetectFaceLandmarksRequest(), quality = VNDetectFaceCaptureQualityRequest()
        marks.inputFaceObservations = [main]
        quality.inputFaceObservations = [main]
        try handler.perform([marks, quality])
        out.quality = quality.results?.first?.faceCaptureQuality ?? 0
        let size = CGSize(width: CVPixelBufferGetWidth(px), height: CVPixelBufferGetHeight(px))
        // Рамку ищем через два кадра на третий: она дороже остального, а телефон у лица так быстро не исчезает.
        turn += 1
        if turn % 3 == 0 { out.framed = try isFramed(handler, main.boundingBox) }
        if let l = marks.results?.first?.landmarks {
            out.eyes = max(Self.open(l.leftEye?.pointsInImage(imageSize: size)), Self.open(l.rightEye?.pointsInImage(imageSize: size)))
        }
        guard let l = marks.results?.first?.landmarks, let points = Self.points(l, size),
              let t = FaceAlign.transform(from: points) else { return out }
        (out.noseX, out.noseY) = Self.nose(points)
        out.print = try embed(CIImage(cvPixelBuffer: px).transformed(by: t))
        return out
    }

    private func isFramed(_ handler: VNImageRequestHandler, _ box: CGRect) throws -> Bool {
        let find = VNDetectRectanglesRequest()
        find.minimumAspectRatio = 0.35
        find.maximumAspectRatio = 1
        find.minimumSize = 0.2
        find.minimumConfidence = 0.6
        find.quadratureTolerance = 25
        find.maximumObservations = 8
        try handler.perform([find])
        return (find.results ?? []).contains { FaceLiveness.isFrame([$0.topLeft, $0.topRight, $0.bottomRight, $0.bottomLeft], around: box) }
    }

    /// Насколько открыт глаз: высота его контура к ширине, вдоль самого глаза.
    static func open(_ p: [CGPoint]?) -> Double {
        guard let p, p.count >= 4, let a = p.min(by: { $0.x < $1.x }), let b = p.max(by: { $0.x < $1.x }) else { return 0 }
        let w = hypot(b.x - a.x, b.y - a.y)
        guard w > 1 else { return 0 }
        let off = p.map { (($0.x - a.x) * (b.y - a.y) - ($0.y - a.y) * (b.x - a.x)) / w }
        return Double((off.max()! - off.min()!) / w)
    }

    /// Отпечаток уже выровненного лица 112×112.
    func embed(_ image: CIImage) throws -> FacePrint? {
        context.render(image, to: face, bounds: CGRect(x: 0, y: 0, width: FaceAlign.side, height: FaceAlign.side), colorSpace: nil)
        let r = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["face": MLFeatureValue(pixelBuffer: face)]))
        guard let a = r.featureValue(for: "embedding")?.multiArrayValue else { return nil }
        return FacePrint((0 ..< a.count).map { a[$0].floatValue })
    }

    /// Где кончик носа относительно глаз: по нему видно, в какую сторону повернулась голова.
    /// Мерим расстоянием от глаз до рта: расстояние между глазами при повороте сжимается, и нос «уезжал» бы вниз.
    static func nose(_ p: [CGPoint]) -> (x: Double, y: Double) {
        let axis = CGPoint(x: p[1].x - p[0].x, y: p[1].y - p[0].y), n = hypot(axis.x, axis.y)
        let eyes = CGPoint(x: (p[0].x + p[1].x) / 2, y: (p[0].y + p[1].y) / 2)
        func local(_ q: CGPoint) -> CGPoint {
            let d = CGPoint(x: q.x - eyes.x, y: q.y - eyes.y)
            return CGPoint(x: (d.x * axis.x + d.y * axis.y) / n, y: (d.x * axis.y - d.y * axis.x) / n)
        }
        guard n > 0 else { return (0, 0) }
        let tip = local(p[2]), mouth = local(CGPoint(x: (p[3].x + p[4].x) / 2, y: (p[3].y + p[4].y) / 2))
        guard mouth.y > 1 else { return (0, 0) }
        return (tip.x / mouth.y, tip.y / mouth.y)
    }

    /// Пять точек лица в координатах снимка. «Левое» и «правое» — как на снимке, а не как у человека.
    private static func points(_ l: VNFaceLandmarks2D, _ size: CGSize) -> [CGPoint]? {
        func center(_ r: VNFaceLandmarkRegion2D?) -> CGPoint? {
            guard let p = r?.pointsInImage(imageSize: size), !p.isEmpty else { return nil }
            return CGPoint(x: p.reduce(0) { $0 + $1.x } / CGFloat(p.count), y: p.reduce(0) { $0 + $1.y } / CGFloat(p.count))
        }
        guard let a = center(l.leftEye), let b = center(l.rightEye),
              let lips = l.outerLips?.pointsInImage(imageSize: size), lips.count > 2 else { return nil }
        let (left, right) = a.x <= b.x ? (a, b) : (b, a)
        // Вдоль линии глаз: при наклоне головы самый левый пиксель рта — не всегда его угол.
        let axis = CGPoint(x: right.x - left.x, y: right.y - left.y)
        func along(_ p: CGPoint) -> CGFloat { p.x * axis.x + p.y * axis.y }
        func down(_ p: CGPoint) -> CGFloat { (p.x - left.x) * axis.y - (p.y - left.y) * axis.x }
        guard let mouthL = lips.min(by: { along($0) < along($1) }), let mouthR = lips.max(by: { along($0) < along($1) }),
              // Кончик носа — нижняя точка его спинки.
              let nose = l.noseCrest?.pointsInImage(imageSize: size).max(by: { down($0) < down($1) }) ?? center(l.nose) else { return nil }
        return [left, right, nose, mouthL, mouthR]
    }
}
